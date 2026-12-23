// AquariumPlate.swift
// rootshell

import Metal
import simd

/// The still reef, rendered like a photograph: dozens of passes with a jittered
/// lens, sun and sky average into soft shadows, open-sky occlusion, depth of
/// field and clean edges. The live frame then relights it for the cost of a few
/// texture reads.
final class AquariumPlate {
    /// What the picture depends on. A change calls for a new plate.
    struct Look: Equatable {
        var light: SIMD4<Float>
        var lightColor: SIMD3<Float>
        var water: SIMD4<Float>
        var fill: SIMD4<Float>      // w light shafts

        func mixed(with other: Look, _ t: Float) -> Look {
            Look(light: light + (other.light - light) * t, lightColor: lightColor + (other.lightColor - lightColor) * t,
                 water: water + (other.water - water) * t, fill: fill + (other.fill - fill) * t)
        }
    }

    let layout: AquariumReefLayout
    let look: Look
    let extent: SIMD2<Float>        // half width and height at the focus plane
    let width: Int, height: Int
    let ambient, direct, depth, glass, keyShadow: MTLTexture
    let keyProjection: simd_float4x4
    private(set) var samples = 0
    let sampleTarget: Int
    var isFinished: Bool { samples >= sampleTarget }

    private let assets: AquariumAssets
    private let items: MTLBuffer
    private let smallStart: Int, colonyStart: Int, glassRockStart: Int, glassStart: Int
    /// Released with the last sample.
    private var scratch: Scratch?
    private struct Scratch {
        let ambient, direct, zbuffer, glass, glassZ, key, sky: MTLTexture
        /// Lattice vertices of the large, small and foreground forms, in that order.
        let shaped: MTLBuffer
    }
    private static let shapedStride = 32

    init(assets: AquariumAssets, destination: AquariumDestination, width: Int, height: Int, extent: SIMD2<Float>, look: Look,
         shadowSize: Int, sampleTarget: Int) throws {
        self.assets = assets
        self.width = width; self.height = height
        self.extent = extent
        self.look = look
        self.sampleTarget = sampleTarget
        layout = AquariumReefLayout(destination: destination, halfWidth: extent.x)
        smallStart = layout.large.count
        colonyStart = smallStart + layout.small.count
        glassRockStart = colonyStart + layout.colonies.count
        glassStart = glassRockStart + layout.foregroundRocks.count
        let device = assets.device
        items = try AquariumAssets.buffer(device, layout.large + layout.small + layout.colonies.map(\.item)
                                          + layout.foregroundRocks + layout.foreground.map(\.item), "Aquarium reef")
        let hdr = AquariumAssets.sceneFormat
        func make(_ w: Int, _ h: Int, _ format: MTLPixelFormat, _ label: String, transient: Bool = false) throws -> MTLTexture {
            try AquariumAssets.texture(device, w, h, format, "Aquarium " + label, transient: transient)
        }
        ambient = try make(width, height, hdr, "plate ambient")
        direct = try make(width, height, hdr, "plate direct")
        depth = try make(width, height, .r32Float, "plate depth")
        glass = try make(width / 2, height / 2, hdr, "plate glass")
        keyShadow = try make(shadowSize, shadowSize, AquariumAssets.shadowFormat, "plate key shadow")
        scratch = Scratch(ambient: try make(width, height, hdr, "sample ambient"), direct: try make(width, height, hdr, "sample direct"),
                          zbuffer: try make(width, height, .depth32Float, "sample z", transient: true),
                          glass: try make(width / 2, height / 2, hdr, "sample glass"),
                          glassZ: try make(width / 2, height / 2, .depth32Float, "sample glass z", transient: true),
                          key: try make(shadowSize, shadowSize, AquariumAssets.shadowFormat, "sample key"),
                          sky: try make(shadowSize, shadowSize, AquariumAssets.shadowFormat, "sample sky"),
                          shaped: try Self.shapedBuffer(assets, layout))
        keyProjection = Self.shadowProjection(toward: look.light.xyz, halfWidth: extent.x)
    }

    private static func shapedBuffer(_ assets: AquariumAssets, _ layout: AquariumReefLayout) throws -> MTLBuffer {
        let count = (layout.large.count + layout.foregroundRocks.count) * assets.largeGrid.vertexCount
            + layout.small.count * assets.smallGrid.vertexCount
        guard let buffer = assets.device.makeBuffer(length: count * shapedStride, options: .storageModePrivate) else {
            throw AquariumFailure.unavailable("Reef shapes")
        }
        buffer.label = "Aquarium reef shapes"
        return buffer
    }
    /// Where each lattice group starts, in vertices.
    private var smallShapes: Int { layout.large.count * assets.largeGrid.vertexCount }
    private var glassShapes: Int { smallShapes + layout.small.count * assets.smallGrid.vertexCount }

    private func shape(_ command: MTLCommandBuffer, _ shaped: MTLBuffer, _ u: inout AquariumUniforms) {
        guard let encoder = command.makeComputeCommandEncoder() else { return }
        encoder.label = "Aquarium reef shapes"
        encoder.setComputePipelineState(assets.shapePipeline)
        encoder.setBuffer(items, offset: 0, index: 0)
        encoder.setBytes(&u, length: MemoryLayout<AquariumUniforms>.stride, index: 2)
        for (grid, first, count, start) in [(assets.largeGrid, 0, layout.large.count, 0),
                                            (assets.smallGrid, smallStart, layout.small.count, smallShapes),
                                            (assets.largeGrid, glassRockStart, layout.foregroundRocks.count, glassShapes)] where count > 0 {
            var columns = grid.columns, first = UInt32(first)
            encoder.setBytes(&columns, length: 4, index: 1)
            encoder.setBytes(&first, length: 4, index: 3)
            encoder.setBuffer(shaped, offset: start * Self.shapedStride, index: 4)
            encoder.dispatchThreadgroups(MTLSize(width: (grid.vertexCount + 63) / 64, height: count, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        }
        encoder.endEncoding()
    }

    private static func shadowProjection(toward light: SIMD3<Float>, halfWidth: Float) -> simd_float4x4 {
        let center = SIMD3<Float>(0, -0.6, -5.5)
        let radius = simd_length(SIMD3(halfWidth + 6, 5, 13))
        return AquariumMatrix.orthographic(halfWidth: radius, halfHeight: radius, near: 1, far: 2 * radius + 6)
            * AquariumMatrix.lookAt(eye: center + light * (radius + 3), target: center)
    }

    /// Points spread evenly over the unit square; `stride` decorrelates the uses.
    private func point(_ index: Int, stride: Int) -> SIMD2<Float> {
        let i = Double((index * stride) % sampleTarget) + 0.5
        return SIMD2(Float((i * 0.7548776662466927).truncatingRemainder(dividingBy: 1)),
                     Float((i * 0.5698402909980532).truncatingRemainder(dividingBy: 1)))
    }

    /// Adds one sample.
    func render(into command: MTLCommandBuffer) {
        guard let scratch, !isFinished else { return }
        let first = samples == 0
        let pixel = point(samples, stride: 1) - 0.5
        let lens = point(samples, stride: 7), sun = point(samples, stride: 11), dome = point(samples, stride: 13)
        var u = AquariumUniforms()
        u.camera = SIMD4(AquariumTank.eye, 0)
        // The sun is a soft disc: water scatters it over several degrees.
        let light = look.light.xyz
        let side = simd_normalize(simd_cross(light, SIMD3(0, 0, 1))), other = simd_cross(light, side)
        let sunRadius = first ? 0 : sqrt(sun.x) * 0.055, sunAngle = sun.y * 2 * .pi
        u.light = SIMD4(simd_normalize(light + (side * cos(sunAngle) + other * sin(sunAngle)) * sunRadius), look.light.w)
        let up = 0.06 + 0.94 * dome.x, around = dome.y * 2 * .pi, flat = sqrt(max(1 - up * up, 0))
        let sky = SIMD3(cos(around) * flat, up, sin(around) * flat)
        u.sky = SIMD4(sky, 2)
        u.lightColor = SIMD4(look.lightColor, 0)
        u.water = look.water
        u.fill = look.fill
        u.frame = SIMD4(extent.x, extent.y, 0, 0)
        u.keyProjection = first ? keyProjection : Self.shadowProjection(toward: u.light.xyz, halfWidth: extent.x)
        u.skyProjection = Self.shadowProjection(toward: sky, halfWidth: extent.x)
        let lensRadius = first ? 0 : sqrt(lens.x) * 0.05, lensAngle = lens.y * 2 * .pi
        let shift = SIMD2(cos(lensAngle), sin(lensAngle)) * lensRadius
        let jitter = first ? .zero : pixel * SIMD2(2 / Float(width), 2 / Float(height))
        u.viewProjection = AquariumMatrix.slide(jitter) * AquariumCamera.projection(extent: extent)
            * AquariumCamera.lens(shift) * AquariumCamera.view

        if first { shape(command, scratch.shaped, &u) }
        shadow(command, first ? keyShadow : scratch.key, u.keyProjection, &u)
        shadow(command, scratch.sky, u.skyProjection, &u)
        let key = first ? keyShadow : scratch.key

        let pass = MTLRenderPassDescriptor()
        for (i, target) in [scratch.ambient, scratch.direct].enumerated() {
            pass.colorAttachments[i].texture = target
            pass.colorAttachments[i].loadAction = .clear
            pass.colorAttachments[i].storeAction = .store
            pass.colorAttachments[i].clearColor = MTLClearColorMake(0, 0, 0, 0)
        }
        // Depth comes from the first sample alone, through the middle of the lens.
        pass.colorAttachments[2].texture = depth
        pass.colorAttachments[2].loadAction = first ? .clear : .load
        pass.colorAttachments[2].storeAction = .store
        pass.colorAttachments[2].clearColor = MTLClearColorMake(1, 0, 0, 0)
        attach(scratch.zbuffer, to: pass)
        if !first {
            // The pipeline writes three targets; later samples send depth nowhere.
            pass.colorAttachments[2].texture = laterDepth
            pass.colorAttachments[2].loadAction = .dontCare
            pass.colorAttachments[2].storeAction = .dontCare
        }
        if let encoder = command.makeRenderCommandEncoder(descriptor: pass) {
            encoder.label = "Aquarium reef sample"
            begin(encoder, &u, key: key, sky: scratch.sky)
            draw(encoder, reef: assets.reefPipeline, branch: assets.branchPipeline, projection: u.viewProjection)
            encoder.endEncoding()
        }

        let glassPass = MTLRenderPassDescriptor()
        glassPass.colorAttachments[0].texture = scratch.glass
        glassPass.colorAttachments[0].loadAction = .clear
        glassPass.colorAttachments[0].storeAction = .store
        glassPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        attach(scratch.glassZ, to: glassPass)
        if let encoder = command.makeRenderCommandEncoder(descriptor: glassPass) {
            encoder.label = "Aquarium glass sample"
            begin(encoder, &u, key: key, sky: scratch.sky)
            var projection = u.viewProjection
            encoder.setVertexBytes(&projection, length: 64, index: 4)
            encoder.setRenderPipelineState(assets.glassReefPipeline)
            grid(encoder, assets.largeGrid, first: glassRockStart, count: layout.foregroundRocks.count, shapes: glassShapes)
            encoder.setRenderPipelineState(assets.glassBranchPipeline)
            branches(encoder, layout.foreground, first: glassStart)
            encoder.endEncoding()
        }

        let share = 1 / Float(samples + 1)
        average(command, assets.averagePipeline, from: [scratch.ambient, scratch.direct], to: [ambient, direct], share: share)
        average(command, assets.averageGlassPipeline, from: [scratch.glass], to: [glass], share: share)
        samples += 1
        // Submitted command buffers keep the scratch textures alive until they finish.
        if isFinished { self.scratch = nil; discardedDepth = nil }
    }

    private var discardedDepth: MTLTexture?
    private var laterDepth: MTLTexture? {
        if discardedDepth == nil {
            discardedDepth = try? AquariumAssets.texture(assets.device, width, height, .r32Float, "Aquarium unused depth", transient: true)
        }
        return discardedDepth
    }

    private func attach(_ z: MTLTexture, to pass: MTLRenderPassDescriptor, store: Bool = false) {
        pass.depthAttachment.texture = z
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = store ? .store : .dontCare
        pass.depthAttachment.clearDepth = 1
    }
    private func begin(_ encoder: MTLRenderCommandEncoder, _ u: inout AquariumUniforms, key: MTLTexture, sky: MTLTexture) {
        encoder.setDepthStencilState(assets.writeDepth)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(items, offset: 0, index: 0)
        encoder.setFragmentBuffer(items, offset: 0, index: 0)
        encoder.setVertexBytes(&u, length: MemoryLayout<AquariumUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&u, length: MemoryLayout<AquariumUniforms>.stride, index: 2)
        encoder.setFragmentTexture(key, index: 0)
        encoder.setFragmentTexture(sky, index: 1)
    }
    private func shadow(_ command: MTLCommandBuffer, _ map: MTLTexture, _ projection: simd_float4x4, _ u: inout AquariumUniforms) {
        let pass = MTLRenderPassDescriptor()
        attach(map, to: pass, store: true)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Aquarium reef shadow"
        encoder.setDepthStencilState(assets.writeDepth)
        encoder.setCullMode(.none)
        encoder.setDepthBias(1, slopeScale: 1.6, clamp: 0.01)
        encoder.setVertexBuffer(items, offset: 0, index: 0)
        encoder.setVertexBytes(&u, length: MemoryLayout<AquariumUniforms>.stride, index: 2)
        draw(encoder, reef: assets.reefShadowPipeline, branch: assets.branchShadowPipeline, projection: projection)
        encoder.endEncoding()
    }
    private func draw(_ encoder: MTLRenderCommandEncoder, reef: MTLRenderPipelineState, branch: MTLRenderPipelineState,
                      projection: simd_float4x4) {
        var projection = projection
        encoder.setVertexBytes(&projection, length: 64, index: 4)
        encoder.setRenderPipelineState(reef)
        grid(encoder, assets.largeGrid, first: 0, count: layout.large.count, shapes: 0)
        grid(encoder, assets.smallGrid, first: smallStart, count: layout.small.count, shapes: smallShapes)
        encoder.setRenderPipelineState(branch)
        branches(encoder, layout.colonies, first: colonyStart)
    }
    private func grid(_ encoder: MTLRenderCommandEncoder, _ grid: AquariumAssets.Grid, first: Int, count: Int, shapes: Int) {
        guard count > 0, let shaped = scratch?.shaped else { return }
        var columns = grid.columns, first = UInt32(first)
        encoder.setVertexBytes(&columns, length: 4, index: 1)
        encoder.setVertexBytes(&first, length: 4, index: 3)
        encoder.setVertexBuffer(shaped, offset: shapes * Self.shapedStride, index: 5)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: grid.indexCount, indexType: .uint32,
                                      indexBuffer: grid.indices, indexBufferOffset: 0, instanceCount: count)
    }
    private func branches(_ encoder: MTLRenderCommandEncoder, _ colonies: [AquariumReefLayout.Colony], first: Int) {
        for (i, colony) in colonies.enumerated() {
            let coral = assets.corals[colony.coral.rawValue]
            var item = UInt32(first + i)
            encoder.setVertexBuffer(coral.pieces, offset: 0, index: 1)
            encoder.setVertexBytes(&item, length: 4, index: 3)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: assets.tube.indexCount, indexType: .uint32,
                                          indexBuffer: assets.tube.indices, indexBufferOffset: 0, instanceCount: coral.count)
        }
    }
    private func average(_ command: MTLCommandBuffer, _ pipeline: MTLRenderPipelineState, from: [MTLTexture], to: [MTLTexture], share: Float) {
        let pass = MTLRenderPassDescriptor()
        for (i, target) in to.enumerated() {
            pass.colorAttachments[i].texture = target
            pass.colorAttachments[i].loadAction = share == 1 ? .clear : .load
            pass.colorAttachments[i].storeAction = .store
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setBlendColor(red: 0, green: 0, blue: 0, alpha: share)
        for (i, source) in from.enumerated() { encoder.setFragmentTexture(source, index: i) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

/// One fixed viewpoint for the reef, the fish and the water.
nonisolated enum AquariumCamera {
    static let view = AquariumMatrix.lookAt(eye: AquariumTank.eye, target: AquariumTank.target)
    /// The matching values in AquariumLighting.h turn depth back into distance.
    static let near: Float = 1, far: Float = 70

    static func projection(extent: SIMD2<Float>) -> simd_float4x4 {
        AquariumMatrix.perspective(tangent: extent / AquariumTank.focus, near: near, far: far)
    }
    /// Moves the eye across the lens while the focus plane stays put.
    static func lens(_ shift: SIMD2<Float>) -> simd_float4x4 {
        simd_float4x4(SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0),
                      SIMD4(-shift.x / AquariumTank.focus, -shift.y / AquariumTank.focus, 1, 0), SIMD4(-shift.x, -shift.y, 0, 1))
    }
}
