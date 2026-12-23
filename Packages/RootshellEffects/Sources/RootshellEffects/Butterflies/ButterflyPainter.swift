// ButterflyPainter.swift
// rootshell

import Metal
import simd

/// The light on a visit, for one theme.
nonisolated struct ButterflyLight: Equatable, Sendable {
    var onLight = false
    /// The theme's background, as encoded sRGB.
    var ground = SIMD3<Float>(0.118, 0.118, 0.18)
    /// Linear tint of the light from behind, taken from the theme.
    var rim = SIMD3<Float>(0.75, 0.85, 1)

    func tile(frame: SIMD4<Float>, pixelsPerPoint: Float, time: Float) -> ButterflyTileUniforms {
        var u = ButterflyTileUniforms()
        u.frame = frame
        u.key = SIMD4(simd_normalize(SIMD3(-0.42, 0.62, 0.66)), 0)
        u.back = SIMD4(simd_normalize(SIMD3(0.55, 0.45, -0.70)), 0)
        if onLight {
            u.keyColor = SIMD4(0.86, 0.84, 0.80, 0)
            u.backColor = SIMD4(0.42, 0.42, 0.42, 0)
            u.ambientHigh = SIMD4(0.42, 0.43, 0.45, 0)
            u.ambientLow = SIMD4(0.27, 0.25, 0.23, 0)
        } else {
            u.keyColor = SIMD4(0.86, 0.82, 0.74, 0)
            u.backColor = SIMD4(rim * 0.62, 0)
            u.ambientHigh = SIMD4(0.20, 0.22, 0.27, 0)
            u.ambientLow = SIMD4(0.09, 0.08, 0.10, 0)
        }
        u.look = SIMD4(onLight ? 1 : 0, pixelsPerPoint, 0, time)
        u.ground = SIMD4(onLight ? .zero : ground * 0.55, 0)
        return u
    }
}

/// How one butterfly is held at an instant, ready to draw.
nonisolated struct ButterflyPose: Sendable {
    var center = SIMD2<Double>.zero
    /// Forewing length in points.
    var size = 50.0
    /// Body axes in view space, as a rotation from model space.
    var turn = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
    /// Wing angle above level, and how it differs between forewing and hindwing or side to side.
    var stroke = 0.2
    var hindStroke = 0.2
    var bank = 0.0
    /// Curl from the stroke's motion, in radians at the tip.
    var flex = 0.0
    var foreSweep = -0.10
    var hindSweep = 0.05
    var droop = 0.35
    var legs = 0.0
    var tongue = 0.0
    var ripple = 0.0
    var presence = 1.0
    /// How far above the page a light theme's shadow falls.
    var altitude = 1.0
}

nonisolated enum ButterflyPainter {
    static func uniforms(_ pose: ButterflyPose, species: ButterflySpecies, pigments: ButterflyPigments,
                         pictures: ButterflyWingPictures, light: ButterflyLight, time: Double) -> ButterflyUniforms {
        var u = ButterflyUniforms()
        u.right = SIMD4(pose.turn.act(SIMD3(1, 0, 0)), 0)
        u.forward = SIMD4(pose.turn.act(SIMD3(0, 1, 0)), 0)
        u.up = SIMD4(pose.turn.act(SIMD3(0, 0, 1)), 0)
        u.place = SIMD4(Float(pose.center.x), Float(pose.center.y), Float(pose.size), Float(pose.presence))
        func wing(_ side: Double, hind: Bool) -> SIMD4<Float> {
            let stroke = (hind ? pose.hindStroke : pose.stroke) + side * pose.bank
            return SIMD4(Float(stroke), Float(pose.flex * (hind ? 0.6 : 0.9) - 0.16), Float(hind ? pose.hindSweep : pose.foreSweep), Float(-pose.flex * (hind ? 0.5 : 0.8)))
        }
        u.wings = (wing(-1, hind: false), wing(1, hind: false), wing(-1, hind: true), wing(1, hind: true))
        u.rects = (pictures.fore, pictures.hind)
        u.body = SIMD4(Float(pose.droop), species.gloss, Float((time * 5).truncatingRemainder(dividingBy: 2 * .pi)), Float(pose.ripple))
        let lod = Float(log2(Double(pictures.pigment.width))) - 4.2
        if light.onLight {
            u.shadow = SIMD4(Float(pose.size * 0.20 * pose.altitude), Float(pose.size * 0.34 * pose.altitude), lod - 1 + Float(pose.altitude), Float(0.30 - 0.10 * pose.altitude) * (species == .glasswing ? 0.45 : 1))
        } else {
            let near = Float(1 - min(pose.altitude, 1))
            u.shadow = SIMD4(Float(pose.size * 0.05), Float(pose.size * 0.09), lod + 0.6 - near, 0.62 * near)
            u.halo.x = 0.26 * (1 - 0.7 * near)
        }
        u.fur = SIMD4(species.furColor(pigments), 1)
        u.band = species.bandColor(pigments)
        u.limb = SIMD4(simd_mix(pigments.dark, pigments.accent, SIMD3(repeating: 0.22)), 1)
        return u
    }

    static func draw(_ e: MTLRenderCommandEncoder, assets: ButterflyAssets, tile: ButterflyTileUniforms, uniforms: ButterflyUniforms,
                     pictures: ButterflyWingPictures, strands: [ButterflyStrand], motes: [ButterflyMote]) {
        var tile = tile, u = uniforms
        let tileSize = MemoryLayout<ButterflyTileUniforms>.stride, size = MemoryLayout<ButterflyUniforms>.stride
        e.setVertexBytes(&tile, length: tileSize, index: 0)
        e.setFragmentBytes(&tile, length: tileSize, index: 0)
        e.setVertexBytes(&u, length: size, index: 1)
        e.setFragmentBytes(&u, length: size, index: 1)
        e.setFragmentTexture(pictures.pigment, index: 0)
        e.setFragmentTexture(pictures.relief, index: 1)

        func sheet(_ wing: Int32, over: Bool = false) {
            var which = SIMD2(wing, over ? 1 : 0)
            e.setVertexBytes(&which, length: MemoryLayout<SIMD2<Int32>>.stride, index: 2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: ButterflyAssets.gridVertices)
        }
        e.setDepthStencilState(assets.looseDepth)
        if u.shadow.w > 0 {
            e.setRenderPipelineState(assets.glow)
            for wing in Int32(0)..<4 { sheet(wing) }
        }

        // The farther pair first, then the body, then the nearer pair; within a
        // pair the upper side carries the forewing on top, the underside the hindwing.
        e.setDepthStencilState(assets.solidDepth)
        let stroke = u.wings.0.x, facing = u.up.z
        let leftDepth = -u.right.z * cos(stroke) + u.up.z * sin(stroke), rightDepth = u.right.z * cos(stroke) + u.up.z * sin(stroke)
        let sides: [Int32] = leftDepth < rightDepth ? [0, 1] : [1, 0]
        func pair(_ side: Int32) {
            e.setRenderPipelineState(assets.wing)
            let tilt = side == 0 ? -u.wings.0.x : u.wings.1.x
            let upper = facing * cos(tilt) - u.right.z * sin(tilt) > 0
            sheet(upper ? side + 2 : side)
            sheet(upper ? side : side + 2, over: true)
        }
        pair(sides[0])
        if min(leftDepth, rightDepth) < 0, max(leftDepth, rightDepth) >= 0 { torso(e, assets, &tile, u, strands); pair(sides[1]) }
        else { pair(sides[1]); torso(e, assets, &tile, u, strands) }

        if !motes.isEmpty {
            e.setDepthStencilState(assets.looseDepth)
            e.setRenderPipelineState(assets.mote)
            e.setVertexBytes(motes, length: motes.count * MemoryLayout<ButterflyMote>.stride, index: 1)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: motes.count)
        }
    }

    private static func torso(_ e: MTLRenderCommandEncoder, _ assets: ButterflyAssets, _ tile: inout ButterflyTileUniforms,
                              _ uniforms: ButterflyUniforms, _ strands: [ButterflyStrand]) {
        var u = uniforms
        let size = MemoryLayout<ButterflyUniforms>.stride
        e.setRenderPipelineState(assets.strand)
        e.setVertexBytes(strands, length: strands.count * MemoryLayout<ButterflyStrand>.stride, index: 2)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 30, instanceCount: strands.count)
        e.setRenderPipelineState(assets.body)
        e.setVertexBuffer(assets.bodyVertices, offset: 0, index: 0)
        e.setVertexBytes(&tile, length: MemoryLayout<ButterflyTileUniforms>.stride, index: 1)
        e.setVertexBytes(&u, length: size, index: 2)
        e.drawIndexedPrimitives(type: .triangle, indexCount: assets.bodyIndexCount, indexType: .uint16, indexBuffer: assets.bodyIndices, indexBufferOffset: 0)
        e.setVertexBytes(&tile, length: MemoryLayout<ButterflyTileUniforms>.stride, index: 0)
        e.setVertexBytes(&u, length: size, index: 1)
        e.setRenderPipelineState(assets.hair)
        e.setVertexBuffer(assets.hairs, offset: 0, index: 2)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3, instanceCount: assets.hairCount)
    }
}

nonisolated extension ButterflySpecies {
    /// How strongly the scales shine.
    var gloss: Float {
        switch self {
        case .morpho: 1.5
        case .glasswing: 1.4
        case .blue: 1.2
        case .swallowtail: 0.9
        default: 0.75
        }
    }

    func furColor(_ p: ButterflyPigments) -> SIMD3<Float> {
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { simd_mix(a, b, SIMD3(repeating: t)) }
        return switch self {
        case .monarch: mix(p.dark, p.accent, 0.12)
        case .morpho: mix(p.dark, p.accent, 0.35)
        case .glasswing: mix(p.dark, p.accent, 0.08)
        case .swallowtail: mix(p.dark, p.ground, 0.16)
        case .peacock: mix(p.dark, p.accent, 0.55)
        case .admiral: mix(p.dark, p.accent, 0.40)
        case .blue: mix(p.ground * 0.55, p.light, 0.25)
        }
    }

    /// The abdomen's second colour, with how much of it in w.
    func bandColor(_ p: ButterflyPigments) -> SIMD4<Float> {
        switch self {
        case .swallowtail: SIMD4(p.ground, 0.9)
        case .monarch: SIMD4(p.light * 0.8, 0.12)
        case .glasswing: SIMD4(p.light * 0.7, 0.45)
        case .blue: SIMD4(p.light * 0.8, 0.6)
        case .morpho: SIMD4(p.accent, 0.35)
        case .peacock, .admiral: SIMD4(p.accent, 0.4)
        }
    }
}
