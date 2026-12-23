// AquariumScene.swift
// rootshell

import Metal
import QuartzCore
import simd

/// Draws the aquarium into a texture. Knows nothing about views or display
/// links, so the same code renders on screen and offscreen.
@MainActor
final class AquariumScene {
    /// One frame's surroundings, as the view sees them.
    struct Frame {
        var target: MTLTexture
        var now: CFTimeInterval
        /// Share of the height above the keyboard.
        var fraction: Float = 1
        var paused = false
    }
    private struct Targets {
        let width: Int, height: Int
        let color, depth, scene, rawShafts, shafts, bloomA, bloomB: MTLTexture
    }

    private let assets: AquariumAssets
    private let destination: AquariumDestination
    private let mood: AquariumDestination.Mood
    private var targets: Targets?
    private var shadowMap: MTLTexture?
    private let caustics: MTLTexture
    private var shown: AquariumPlate?
    private var next: AquariumPlate?
    private var nextStart: CFTimeInterval?
    private var wantedKey: PlateKey?
    private var wantedSince: CFTimeInterval = 0
    private var firstShown: CFTimeInterval?
    private struct PlateKey: Equatable { var width, height: Int; var extent: SIMD2<Float>; var look: AquariumPlate.Look }

    /// Plants of one shape, drawn together as instances of one lattice.
    private struct Stand {
        let growth: AquariumAssets.Growth, grid: AquariumAssets.Grid
        let pipeline, shadowPipeline: MTLRenderPipelineState
        let start: Int, count: Int
    }
    private struct PlantKey: Equatable { var density: Double, halfWidth: Float }
    private var plants: MTLBuffer?
    private var stands: [Stand] = []
    private var plantKey: PlantKey?

    private var clock = AquariumClock()
    var simulation: AquariumSimulation
    var configuration = AquariumConfiguration()
    var palette = AquariumPalette.make(configuration: .init(), background: "#1e1e2e", palette: [])
    var quality = AquariumConfiguration.Quality.balanced

    private let instanceBuffers: [MTLBuffer]
    private var bufferIndex = 0
    private static let instanceCapacity = 384
    static let framesInFlight = 3

    init(assets: AquariumAssets, destination: AquariumDestination) throws {
        self.assets = assets
        self.destination = destination
        mood = destination.mood
        simulation = AquariumSimulation(seed: destination.seed)
        caustics = try AquariumAssets.texture(assets.device, 512, 512, .r16Float, "Aquarium caustics", mipmapped: true)
        instanceBuffers = try (0..<Self.framesInFlight).map { index in
            guard let buffer = assets.device.makeBuffer(length: Self.instanceCapacity * MemoryLayout<AquariumInstance>.stride,
                                                        options: .storageModeShared) else { throw AquariumFailure.unavailable("Instance buffer") }
            buffer.label = "Aquarium instances \(index)"
            return buffer
        }
    }

    func suspendClock() { clock.suspend() }

    /// False while the reef is still gathering samples or changing over; a still
    /// aquarium keeps drawing until this turns true.
    var isSettled: Bool { shown?.isFinished == true && next == nil && nextStart == nil && wantedKey == nil && warmth >= 1 }
    private var warmth: Float = 0

    // MARK: Resources

    private func prepareTargets(width: Int, height: Int) throws {
        if targets?.width != width || targets?.height != height {
            let device = assets.device, hdr = AquariumAssets.sceneFormat, samples = AquariumAssets.sampleCount
            func make(_ w: Int, _ h: Int, _ label: String) throws -> MTLTexture {
                try AquariumAssets.texture(device, w, h, hdr, "Aquarium " + label)
            }
            targets = Targets(
                width: width, height: height,
                color: try AquariumAssets.texture(device, width, height, hdr, "Aquarium color", samples: samples, transient: true),
                depth: try AquariumAssets.texture(device, width, height, .depth32Float, "Aquarium depth", samples: samples, transient: true),
                scene: try make(width, height, "scene"), rawShafts: try make(width / 4, height / 4, "raw shafts"),
                shafts: try make(width / 4, height / 4, "shafts"),
                bloomA: try make(width / 4, height / 4, "bloom A"), bloomB: try make(width / 4, height / 4, "bloom B"))
        }
        if shadowMap?.width != quality.shadowSize {
            shadowMap = try AquariumAssets.texture(assets.device, quality.shadowSize, quality.shadowSize, AquariumAssets.shadowFormat, "Aquarium shadows")
        }
    }

    /// Starts a new plate once the size or light has held still for a moment;
    /// until it is ready the old one stretches to fit.
    private func updatePlates(width: Int, height: Int, extent: SIMD2<Float>, look: AquariumPlate.Look, now: CFTimeInterval) throws {
        let key = PlateKey(width: width, height: height, extent: extent, look: look)
        let latest = next ?? shown
        let isCurrent = latest.map { PlateKey(width: $0.width, height: $0.height, extent: $0.extent, look: $0.look) == key } ?? false
        if isCurrent {
            wantedKey = nil
        } else {
            if wantedKey != key { wantedKey = key; wantedSince = now }
            if shown == nil || now - wantedSince > 0.12 {
                let plate = try AquariumPlate(assets: assets, destination: destination, width: width, height: height, extent: extent, look: look,
                                              shadowSize: quality.shadowSize * 2, sampleTarget: quality.reefSamples)
                if shown == nil { shown = plate } else { next = plate; nextStart = nil }
                wantedKey = nil
            }
        }
        if let next, next.samples >= next.sampleTarget / 2, nextStart == nil { nextStart = now }
        if let start = nextStart, now - start >= Self.changeover { shown = next; next = nil; nextStart = nil }
    }
    private static let changeover: CFTimeInterval = 0.45

    /// Everything rooted that sways: kelp by variety, soft corals by pattern, seagrass.
    private func updatePlants(_ layout: AquariumReefLayout) throws {
        let key = PlantKey(density: configuration.kelpDensity, halfWidth: layout.halfWidth)
        guard key != plantKey else { return }
        var records: [AquariumInstance] = []
        stands = []
        func add(_ growth: AquariumAssets.Growth, _ grid: AquariumAssets.Grid, _ pipeline: MTLRenderPipelineState,
                 _ shadow: MTLRenderPipelineState, _ list: [AquariumInstance]) {
            guard !list.isEmpty else { return }
            stands.append(Stand(growth: growth, grid: grid, pipeline: pipeline, shadowPipeline: shadow, start: records.count, count: list.count))
            records += list
        }
        let kelp = AquariumPlants.stand(at: destination, density: key.density, halfWidth: key.halfWidth)
        for (variety, growth) in assets.kelp.enumerated() {
            add(growth, assets.blade, assets.kelpPipeline, assets.kelpShadowPipeline,
                stride(from: variety, to: kelp.count, by: assets.kelp.count).map { kelp[$0] })
        }
        for (pattern, growth) in assets.polyps.enumerated() {
            add(growth, assets.tentacle, assets.tentaclePipeline, assets.tentacleShadowPipeline,
                layout.polyps.filter { $0.pattern == pattern }.map { polyp in
                    AquariumInstance(model: AquariumMatrix.transform(position: polyp.position, scale: SIMD3(repeating: polyp.scale)),
                                     parameters: SIMD4(7, Float(polyp.tone), 1.3 + polyp.position.x, 1), detail: .one)
                })
        }
        add(assets.grass, assets.strap, assets.grassPipeline, assets.grassShadowPipeline,
            AquariumPlants.meadow(at: destination, density: key.density, halfWidth: key.halfWidth, obstacles: layout.obstacles))
        // A new buffer: frames in flight still read the old one.
        plants = records.isEmpty ? nil : try AquariumAssets.buffer(assets.device, records, "Aquarium plants")
        plantKey = key
    }

    private func drawPlants(_ encoder: MTLRenderCommandEncoder, shadow: Bool) {
        guard let plants else { return }
        encoder.setVertexBuffer(plants, offset: 0, index: 1)
        for stand in stands {
            var pieces = UInt32(stand.growth.count)
            encoder.setRenderPipelineState(shadow ? stand.shadowPipeline : stand.pipeline)
            encoder.setVertexBuffer(stand.growth.pieces, offset: 0, index: 0)
            encoder.setVertexBufferOffset(stand.start * MemoryLayout<AquariumInstance>.stride, index: 1)
            encoder.setVertexBytes(&pieces, length: 4, index: 3)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: stand.grid.indexCount, indexType: .uint32,
                                          indexBuffer: stand.grid.indices, indexBufferOffset: 0, instanceCount: stand.growth.count * stand.count)
        }
    }

    // MARK: Frame

    func encode(_ frame: Frame, into command: MTLCommandBuffer) throws {
        let width = frame.target.width, height = frame.target.height
        try prepareTargets(width: width, height: height)
        guard let targets, let shadowMap else { return }
        let delta = clock.advance(now: frame.now, speed: configuration.speed, paused: frame.paused)

        // The tank keeps its size and slides up with the keyboard. Only when
        // little is left, or the view is a sliver, does it also shrink to fit.
        let fraction = min(max(frame.fraction, 0.2), 1), aspect = Float(width) / Float(height)
        let shrink = max(1, (aspect > 1 ? 0.55 : 0.42) / fraction, 1.6 / (AquariumTank.halfHeight * aspect))
        let extent = SIMD2(aspect, 1) * AquariumTank.halfHeight * shrink
        // The sand's near edge rests on the keyboard at any zoom.
        let slide = 1 - 2 * fraction + 1 / shrink
        let light = simd_normalize(SIMD3(Float(configuration.lightAngle) * 1.35 + mood.sunSide, 1.8, mood.sunHeight))
        let palette = self.palette.adapted(to: mood), haze = Float(configuration.haze)
        let wanted = AquariumPlate.Look(light: SIMD4(light, Float(configuration.lightIntensity) * mood.strength), lightColor: palette.light,
                                        water: SIMD4(palette.water, (0.016 + haze * 0.125) * mood.haze),
                                        fill: SIMD4(palette.fill, (0.35 + haze * 1.1) * mood.shafts))
        try updatePlates(width: width, height: height, extent: extent, look: wanted, now: frame.now)
        guard let shown else { return }
        for _ in 0..<quality.reefSamplesPerFrame { (next ?? shown).render(into: command) }
        if firstShown == nil, shown.samples >= min(12, shown.sampleTarget) { firstShown = frame.now }
        warmth = firstShown.map { frame.paused ? 1 : min(Float((frame.now - $0) / 0.8), 1) } ?? 0

        let change = nextStart.map { min(max(Float((frame.now - $0) / Self.changeover), 0), 1) } ?? 0
        // The water and everything in it change over together with the reef.
        let blend = change * change * (3 - 2 * change)
        let look = next.map { shown.look.mixed(with: $0.look, blend) } ?? shown.look
        // Plants keep the roots of whichever reef is more visible.
        try updatePlants(change > 0.5 ? (next ?? shown).layout : shown.layout)

        var u = AquariumUniforms()
        u.viewProjection = AquariumMatrix.slide(SIMD2(0, slide)) * AquariumCamera.projection(extent: extent) * AquariumCamera.view
        let shadowCenter = SIMD3<Float>(0, 0.2, -1.8)
        u.keyProjection = AquariumMatrix.orthographic(halfWidth: extent.x + 2.5, halfHeight: 7.5, near: 1, far: 34)
            * AquariumMatrix.lookAt(eye: shadowCenter + simd_normalize(look.light.xyz) * 17, target: shadowCenter)
        u.skyProjection = shown.keyProjection
        u.camera = SIMD4(AquariumTank.eye, Float(clock.time.truncatingRemainder(dividingBy: 512 * Double.pi)))
        u.light = look.light
        u.lightColor = SIMD4(look.lightColor, Float(configuration.caustics))
        u.water = look.water
        u.fill = look.fill
        u.grade = SIMD4(Float(configuration.exposure), Float(configuration.saturation), Float(configuration.bloom), warmth * warmth * (3 - 2 * warmth))
        u.composition = SIMD4(Float(configuration.intensity), Float(configuration.readingProtection), palette.isLight ? 1 : 0, Float(configuration.currentStrength))
        u.frame = SIMD4(extent.x, extent.y, slide / 2, 1 / Float(shadowMap.width))
        let shownScale = extent / shown.extent
        let nextScale = next.map { extent / $0.extent } ?? shownScale
        u.plate = SIMD4(shownScale.x, shownScale.y, nextScale.x, nextScale.y)
        u.blend = SIMD4(blend, fraction, 0, 0)

        bufferIndex = (bufferIndex + 1) % instanceBuffers.count
        let layout = change > 0.5 ? (next ?? shown).layout : shown.layout
        let ceiling = AquariumTank.target.y + extent.y * (1 - slide) - 0.75
        simulation.configure(count: configuration.fishCount, tank: .init(halfWidth: extent.x, ceiling: min(ceiling, 4.0), anemone: layout.anemone, obstacles: layout.obstacles))
        simulation.advance(delta: delta, current: Float(configuration.currentStrength))
        let school = writeFish(to: instanceBuffers[bufferIndex])
        let particles = writeParticles(to: instanceBuffers[bufferIndex], after: simulation.fish.count, extent: extent, vents: layout.vents)

        encodeCaustics(command, &u)
        encodeShadows(command, shadowMap, &u, school: school)
        encodeShafts(command, targets, shown, &u)
        encodeLive(command, targets, shown, shadowMap, &u, school: school, particles: particles)
        encodeBloom(command, targets)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = frame.target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Aquarium composite"
        encoder.setRenderPipelineState(assets.compositePipeline)
        bind(encoder, &u)
        encoder.setFragmentTexture(targets.scene, index: 0)
        encoder.setFragmentTexture(targets.bloomA, index: 1)
        encoder.setFragmentTexture(targets.shafts, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func bind(_ encoder: MTLRenderCommandEncoder, _ u: inout AquariumUniforms) {
        encoder.setVertexBytes(&u, length: MemoryLayout<AquariumUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&u, length: MemoryLayout<AquariumUniforms>.stride, index: 2)
        encoder.setCullMode(.none)
    }

    private func encodeCaustics(_ command: MTLCommandBuffer, _ u: inout AquariumUniforms) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = caustics
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Aquarium caustics"
        encoder.setRenderPipelineState(assets.causticPipeline)
        bind(encoder, &u)
        var columns = assets.causticGrid.columns, size = Float(caustics.width)
        encoder.setVertexBytes(&columns, length: 4, index: 0)
        encoder.setFragmentBytes(&size, length: 4, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: assets.causticGrid.indexCount, indexType: .uint32,
                                      indexBuffer: assets.causticGrid.indices, indexBufferOffset: 0)
        encoder.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: caustics)
        blit.endEncoding()
    }

    private func encodeShadows(_ command: MTLCommandBuffer, _ map: MTLTexture, _ u: inout AquariumUniforms, school: [Range<Int>]) {
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = map
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Aquarium shadows"
        encoder.setDepthStencilState(assets.writeDepth)
        encoder.setDepthBias(1, slopeScale: 1.8, clamp: 0.01)
        bind(encoder, &u)
        drawPlants(encoder, shadow: true)
        encoder.setRenderPipelineState(assets.fishShadowPipeline)
        drawFish(encoder, school) { ($0.solidCount + $0.finCount, 0) }
        encoder.endEncoding()
    }

    private func encodeShafts(_ command: MTLCommandBuffer, _ targets: Targets, _ shown: AquariumPlate, _ u: inout AquariumUniforms) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.rawShafts
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Aquarium light shafts"
        encoder.setRenderPipelineState(assets.shaftPipeline)
        bind(encoder, &u)
        encoder.setFragmentTexture(shown.depth, index: 0)
        encoder.setFragmentTexture(caustics, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        post(command, targets.shafts, assets.softenPipeline, targets.rawShafts)
    }

    private func encodeLive(_ command: MTLCommandBuffer, _ targets: Targets, _ shown: AquariumPlate, _ shadowMap: MTLTexture,
                            _ u: inout AquariumUniforms, school: [Range<Int>], particles: Int) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.color
        pass.colorAttachments[0].resolveTexture = targets.scene
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = targets.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Aquarium live scene"
        bind(encoder, &u)
        encoder.setRenderPipelineState(assets.backdropPipeline)
        encoder.setDepthStencilState(assets.setDepth)
        let next = self.next
        for (i, texture) in [shown.ambient, shown.direct, shown.depth, next?.ambient ?? assets.blank, next?.direct ?? assets.blank,
                             next?.depth ?? assets.blank, caustics, shadowMap].enumerated() {
            encoder.setFragmentTexture(texture, index: i)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setDepthStencilState(assets.writeDepth)
        encoder.setFragmentTexture(shown.keyShadow, index: 8)
        drawPlants(encoder, shadow: false)
        encoder.setFragmentTexture(assets.skins, index: 0)
        encoder.setFragmentTexture(assets.reliefs, index: 1)
        encoder.setFragmentTexture(assets.fins, index: 2)
        encoder.setRenderPipelineState(assets.fishPipeline)
        drawFish(encoder, school) { ($0.solidCount, 0) }

        encoder.setDepthStencilState(assets.readDepth)
        encoder.setRenderPipelineState(assets.finPipeline)
        // Fins blend, so they go fish by fish from the back of the tank.
        let instances = instanceBuffers[bufferIndex].contents().assumingMemoryBound(to: AquariumInstance.self)
        for i in (0..<simulation.fish.count).sorted(by: { instances[$0].model.columns.3.z < instances[$1].model.columns.3.z }) {
            var single = [Range<Int>](repeating: 0..<0, count: assets.fish.count)
            single[Int(instances[i].parameters.x)] = i..<i + 1
            drawFish(encoder, single) { ($0.finCount, $0.solidCount) }
        }
        if particles > 0 {
            encoder.setRenderPipelineState(assets.particlePipeline)
            encoder.setVertexBuffer(instanceBuffers[bufferIndex], offset: simulation.fish.count * MemoryLayout<AquariumInstance>.stride, index: 1)
            encoder.setVertexTexture(caustics, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: particles)
        }
        encoder.setDepthStencilState(assets.noDepth)
        encoder.setRenderPipelineState(assets.glassPipeline)
        encoder.setFragmentTexture(shown.glass, index: 0)
        encoder.setFragmentTexture(next?.glass ?? assets.blank, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// One full-screen filter pass; without a pipeline it only clears.
    private func post(_ command: MTLCommandBuffer, _ target: MTLTexture, _ pipeline: MTLRenderPipelineState?, _ source: MTLTexture,
                      _ direction: SIMD4<Float>? = nil) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = pipeline == nil ? .clear : .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let pipeline {
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(source, index: 0)
            if var direction { encoder.setFragmentBytes(&direction, length: 16, index: 0) }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
    }

    private func encodeBloom(_ command: MTLCommandBuffer, _ targets: Targets) {
        guard configuration.bloom > 0 else { return post(command, targets.bloomA, nil, targets.scene) }
        let step = SIMD2(1 / Float(targets.bloomA.width), 1 / Float(targets.bloomA.height))
        post(command, targets.bloomA, assets.thresholdPipeline, targets.scene)
        // A tight halo, then a second pass that spreads it.
        for spread: Float in [1, 2.4] {
            post(command, targets.bloomB, assets.blurPipeline, targets.bloomA, SIMD4(step.x * spread, 0, 0, 0))
            post(command, targets.bloomA, assets.blurPipeline, targets.bloomB, SIMD4(0, step.y * spread, 0, 0))
        }
    }

    // MARK: Fish

    /// Writes the fish grouped by species and returns each species' range.
    private func writeFish(to buffer: MTLBuffer) -> [Range<Int>] {
        let out = buffer.contents().assumingMemoryBound(to: AquariumInstance.self)
        let instances = simulation.instances
        var next = 0
        return AquariumSpecies.allCases.map { species in
            let start = next
            for (fish, instance) in zip(simulation.fish, instances) where fish.species == species {
                out[next] = instance
                next += 1
            }
            return start..<next
        }
    }
    private func drawFish(_ encoder: MTLRenderCommandEncoder, _ school: [Range<Int>],
                          part: (AquariumAssets.Mesh) -> (count: Int, start: Int)) {
        for (mesh, range) in zip(assets.fish, school) where !range.isEmpty {
            let (count, start) = part(mesh)
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
            encoder.setVertexBuffer(instanceBuffers[bufferIndex], offset: range.lowerBound * MemoryLayout<AquariumInstance>.stride, index: 1)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint32,
                                          indexBuffer: mesh.indices, indexBufferOffset: start * 4, instanceCount: range.count)
        }
    }

    // MARK: Particles

    private func writeParticles(to buffer: MTLBuffer, after start: Int, extent: SIMD2<Float>, vents: [SIMD3<Float>]) -> Int {
        let time = clock.time
        var random = AquariumRandom(seed: 0xB0BB_1E5)
        var records: [AquariumInstance] = []
        func add(_ position: SIMD3<Float>, _ size: Float, kind: Float, wobble: Float = 0, alpha: Float) {
            records.append(AquariumInstance(model: AquariumMatrix.transform(position: position, scale: SIMD3(repeating: size)),
                                            parameters: SIMD4(kind, 0, 0, 0), detail: SIMD4(wobble, 0, 0, alpha)))
        }
        if configuration.bubbles {
            // Loose strings of bubbles escaping from crevices in the reef.
            for (vent, root) in vents.enumerated() {
                let period = random.range(9, 14)
                for i in 0..<9 {
                    let seed = random.unit(), born = Float(i) * random.range(0.26, 0.55)
                    let age = Float((time + Double(seed) * 3 + Double(vent) * 4.1).truncatingRemainder(dividingBy: Double(period))) - born
                    guard age > 0 else { continue }
                    let y = root.y + age * (0.62 + 0.30 * seed)
                    guard y < 5.6 else { continue }
                    let swing = 0.05 + 0.05 * min(age, 2)
                    let x = root.x + sin(age * 5.2 + seed * 20) * swing + Float(configuration.currentStrength) * age * 0.05
                    let z = root.z + cos(age * 4.6 + seed * 9) * swing
                    let size = (0.020 + 0.036 * seed * seed) * (1 + 0.05 * age)
                    add(SIMD3(x, y, z), size, kind: 8, wobble: sin(age * 9 + seed * 30) * 0.16,
                        alpha: min(age * 5, 1) * min((5.6 - y) * 3, 1))
                }
            }
        }
        if configuration.particles {
            for _ in 0..<150 {
                let seed = random.unit(), z = random.range(-9, 9.5)
                let reach = extent.x * (AquariumTank.eye.z - z) / AquariumTank.focus + 0.6
                let drift = Float((Double(seed) + time * Double(random.range(0.002, 0.006))).truncatingRemainder(dividingBy: 1))
                let across = Float((Double(random.unit()) + time * Double(random.range(0.0015, 0.004)) * configuration.currentStrength)
                    .truncatingRemainder(dividingBy: 1))
                let t = Float(time.truncatingRemainder(dividingBy: 512 * .pi))
                let sway = SIMD3(sin(t * 0.3125 + seed * 23), sin(t * 0.21875 + seed * 41), cos(t * 0.25 + seed * 31)) * 0.14
                let position = SIMD3((across * 2 - 1) * reach, 5.4 - drift * 8.2, z) + sway
                add(position, random.range(0.005, 0.012), kind: 9,
                    alpha: 0.60 * min(drift * 12, 1) * min((1 - drift) * 8, 1) * min((1 - across) * 14, 1) * min(across * 14, 1))
            }
        }
        records.sort { $0.model.columns.3.z < $1.model.columns.3.z }
        let count = min(records.count, Self.instanceCapacity - start), stride = MemoryLayout<AquariumInstance>.stride
        records.withUnsafeBytes { raw in
            if let base = raw.baseAddress { memcpy(buffer.contents() + start * stride, base, count * stride) }
        }
        return count
    }
}
