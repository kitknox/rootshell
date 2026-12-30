// ButterflyScene.swift
// rootshell
// Draws a visit with no view code. Each butterfly, and the flower, has a small
// tile of its own that travels with it, so a frame touches the few pixels
// around them and the system recomposites nothing else.

import Foundation
import Metal
import simd

final class ButterflyScene {
    struct Tile: Equatable {
        /// The flower is -1; a butterfly has its visitor's number.
        var id: Int
        /// In points, on whole device pixels.
        var frame: CGRect
        /// Larger is nearer.
        var depth: Double
    }
    static let flowerID = -1

    let assets: ButterflyAssets
    let flock: ButterflyFlock
    var light = ButterflyLight()
    private(set) var time = 0.0
    private var pictures: [Int: (coat: Int, wings: ButterflyWingPictures)] = [:]
    private var conditions = ButterflyFlock.Conditions()

    init(assets: ButterflyAssets, flock: ButterflyFlock) {
        self.assets = assets
        self.flock = flock
    }

    func advance(_ dt: Double, _ conditions: ButterflyFlock.Conditions) {
        self.conditions = conditions
        time += min(max(dt, 0), 0.1)
        flock.advance(dt, conditions)
    }

    /// Frames a second worth drawing right now.
    var demand: Double { flock.isEmpty ? 0 : (flock.isLively ? 60 : 30) }

    /// The stem is only swaying, not being landed on.
    var isFlowerSlow: Bool { flock.flower?.isStill == true || !flock.visitors.contains { $0.grip > 0 } }

    func forget() { pictures = [:] }

    // MARK: Tiles

    func tiles(scale: Double) -> [Tile] {
        var tiles: [Tile] = []
        let view = CGRect(origin: .zero, size: conditions.size)
        func snapped(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX * scale).rounded(.down) / scale, y: (r.minY * scale).rounded(.down) / scale,
                   width: (r.width * scale).rounded(.up) / scale, height: (r.height * scale).rounded(.up) / scale)
        }
        if let flower = flock.flower, flower.growth > 0 {
            tiles.append(Tile(id: Self.flowerID, frame: snapped(flower.bounds(width: Double(conditions.size.width), floor: conditions.floor)), depth: 0))
        }
        for visitor in flock.visitors where visitor.isAbroad {
            // Wide enough for spread wings, their halo and the dust behind them.
            let reach = visitor.size * 1.42, fall = light.onLight ? visitor.size * 0.34 : 0
            let frame = CGRect(x: visitor.position.x - reach, y: visitor.position.y - reach, width: 2 * reach + fall, height: 2 * reach + fall)
            guard frame.intersects(view) else { continue }
            tiles.append(Tile(id: visitor.id, frame: snapped(frame), depth: 1 + visitor.pose.size / 1000 + Double(visitor.id % 8) * 1e-4))
        }
        return tiles
    }

    /// Paints wings for new arrivals and drops those of the departed.
    func prepare(_ command: MTLCommandBuffer, scale: Double) throws {
        let present = Set(flock.visitors.map(\.id))
        pictures = pictures.filter { present.contains($0.key) }
        for visitor in flock.visitors where pictures[visitor.id]?.coat != visitor.coat {
            let wings = try assets.painter.encode(command, species: visitor.species, pigments: visitor.pigments,
                                                  seed: Int32(visitor.seed * 97),
                                                  resolution: ButterflyWingPainter.resolution(pixels: visitor.size * scale))
            pictures[visitor.id] = (visitor.coat, wings)
            return // One a frame: new arrivals are still off screen.
        }
    }

    func draw(_ tile: Tile, into e: MTLRenderCommandEncoder, scale: Double) {
        let f = tile.frame
        let uniforms = light.tile(frame: SIMD4(Float(f.minX), Float(f.minY), Float(f.width), Float(f.height)), pixelsPerPoint: Float(scale), time: Float(time.truncatingRemainder(dividingBy: 600)))
        if tile.id == Self.flowerID {
            flock.flower?.draw(e, assets: assets, tile: uniforms, width: Double(conditions.size.width), floor: conditions.floor, time: time.truncatingRemainder(dividingBy: 600))
            return
        }
        guard let visitor = flock.visitors.first(where: { $0.id == tile.id }), let wings = pictures[tile.id]?.wings else { return }
        let pose = visitor.pose
        let u = ButterflyPainter.uniforms(pose, species: visitor.species, pigments: visitor.pigments, pictures: wings, light: light, time: time)
        let strands = ButterflyBody.strands(legs: Float(pose.legs), tongue: Float(pose.tongue), sway: SIMD2(Float(-pose.bank * 0.4), Float(pose.flex * 0.08)), time: Float(time.truncatingRemainder(dividingBy: 600) + visitor.seed))
        let reach = visitor.size * 1.36
        let motes = visitor.motes.map { mote -> ButterflyMote in
            let t = mote.age / mote.life
            // Gone before it can reach the edge of the tile.
            let near = 1 - ButterflyVisitor.ease((simd_length(mote.position - visitor.position) / reach - 0.62) / 0.38)
            let glint = 0.55 + 0.45 * sin(mote.age * 9 + mote.twinkle)
            let strength = min(t * 8, 1) * (1 - t) * near * glint
            return ButterflyMote(place: SIMD4(Float(mote.position.x), Float(mote.position.y), Float(mote.size), Float(strength)), color: SIMD4(mote.color, 1))
        }
        ButterflyPainter.draw(e, assets: assets, tile: uniforms, uniforms: u, pictures: wings, strands: strands, motes: motes)
    }
}

/// A tile's multisampled attachments. They live only while the GPU draws, so
/// they take no memory of their own.
final class ButterflyTileTarget {
    private let pass = MTLRenderPassDescriptor()
    private var size = SIMD2<Int>.zero

    func encoder(_ command: MTLCommandBuffer, into output: MTLTexture) -> MTLRenderCommandEncoder? {
        let wanted = SIMD2(output.width, output.height)
        if wanted != size {
            func transient(_ format: MTLPixelFormat) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: wanted.x, height: wanted.y, mipmapped: false)
                d.textureType = .type2DMultisample
                d.sampleCount = ButterflyAssets.sampleCount
                d.usage = .renderTarget
                d.storageMode = output.device.supportsFamily(.apple2) ? .memoryless : .private
                return output.device.makeTexture(descriptor: d)
            }
            guard let color = transient(ButterflyAssets.colorFormat), let depth = transient(ButterflyAssets.depthFormat) else { return nil }
            size = wanted
            pass.colorAttachments[0].texture = color
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 1
            pass.depthAttachment.storeAction = .dontCare
        }
        pass.colorAttachments[0].resolveTexture = output
        defer { pass.colorAttachments[0].resolveTexture = nil }
        return command.makeRenderCommandEncoder(descriptor: pass)
    }
}
