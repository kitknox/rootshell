#if !os(visionOS) && !targetEnvironment(macCatalyst)
import Metal
import UIKit

/// Beige Box's plastics: keycaps and case as lit solids, rendered once per
/// size and state by `TerminalTouchBeigeKeyboard.metal` and cached as images.
/// Typing only swaps those images.
extension TerminalTouchRetroArtwork {
    /// One cap's proportions, in points.
    struct BeigeShape: Equatable {
        /// How far the skirt runs out from the face on each side.
        let side: CGFloat, back: CGFloat, front: CGFloat
        let foot: CGFloat
        let height: CGFloat
        /// Depth of the scooped face; negative for a domed Space bar.
        let dish: CGFloat
        /// How far the face moves on screen when the key goes down; whole points keep legends sharp.
        let travel: CGFloat

        init(size: CGSize, role: Role, domed: Bool = false) {
            let small = role == .toolbar || size.height < 32
            let short = min(1, min(size.width, size.height) / (small ? 30 : 36))
            switch role {
            case .preview: (side, back, front, foot, height, travel) = (4.5, 3.5, 7.5, 6, 12, 0)
            default:
                side = (small ? 3 : 3.8) * short
                back = (small ? 1.8 : 2.4) * short
                front = (small ? 5 : 7.6) * short
                foot = (small ? 2.6 : 3.2) * short
                height = small ? 8 : 11
                travel = small ? 1 : 2
            }
            dish = domed ? -1.6 : (small ? 1.4 : 2.1)
        }

        /// The face's center, up from the middle of the cap.
        var lift: CGFloat { (front - back) / 2 }
    }

    /// How a cap sits: its face leans out from the middle of the keyboard, and
    /// `sink` runs from resting (0) to bottomed out (1).
    struct BeigePose: Equatable {
        var domed = false
        /// F and J carry a moulded ridge.
        var homing = false
        var lean: CGFloat = 0
        var sink: CGFloat = 0
        var cacheKey: String { "\(domed)/\(homing)/\(lean)/\(sink)" }
    }

    /// In a dark room the terminal's own light falls on the keys below it.
    static func beigeGlow(_ theme: Theme) -> RGB { theme.dark ? theme.ink.mix(theme.base, 0.35) : .black }
    private static func screenLight(_ glow: RGB, dark: Bool) -> SIMD4<Float> { SIMD4(glow.linear * 0.1, dark ? 1 : 0) }

    static func beigeShell(_ theme: Theme) -> RGB {
        theme.dark ? theme.base.mix(RGB(0.475, 0.435, 0.37), 0.88) : theme.base.mix(RGB(0.825, 0.80, 0.725), 0.86)
    }

    static func beigeCapJob(size: CGSize, scale: CGFloat, material: Material, role: Role, pose: BeigePose) -> BeigeJob {
        let shape = BeigeShape(size: size, role: role, domed: pose.domed)
        // The foot stays put while the plate, and the face with it, moves down.
        let travel = shape.travel * pose.sink
        let cap = BeigeCap(
            frame: SIMD4(Float(size.width), Float(size.height), Float(pose.lean * (1 - 0.35 * pose.sink)), Float(travel - shape.lift)),
            shape: SIMD4(Float(shape.height), role == .preview ? -1 : Float(pose.sink), Float(shape.foot), Float(shape.dish)),
            skirt: SIMD4(Float(shape.side), Float(shape.back), Float(shape.front), Float(padding)),
            face: SIMD4(material.face.linear, material.selected ? 1 : 0),
            screen: screenLight(material.detail, dark: material.dark),
            finish: SIMD4(Float(scale), pose.domed ? 0.8 : 0.15, pose.domed ? 0.5 : 1, Float(-travel)),
            mark: SIMD4(Float(pose.lean), Float(travel - shape.lift + (size.height - shape.back - shape.front) / 2 - min(3.2, size.height * 0.062)), pose.homing ? 1 : 0, 0))
        return BeigeJob(key: "beige-cap/\(material.key)/\(role.rawValue)/\(pose.cacheKey)/\(size.width)/\(size.height)/\(scale)", surface: .cap(cap),
                        size: CGSize(width: size.width + padding * 2, height: size.height + padding * 2), scale: scale)
    }

    static func beigeCaseJob(size: CGSize, scale: CGFloat, top: CGFloat, wells: [CGRect], theme: Theme) -> BeigeJob {
        let trim = BeigeTrim(size: size, wells: wells)
        let floor = beigeShell(theme).mix(.black, theme.dark ? 0.86 : 0.74)
        let box = BeigeCase(
            frame: SIMD4(Float(size.width), Float(size.height), Float(scale), Float(top)),
            shell: SIMD4(beigeShell(theme).linear, Float(wells.count)),
            screen: screenLight(beigeGlow(theme), dark: theme.dark),
            floor: SIMD4(floor.linear, 0),
            trim: SIMD4(Float(trim.badge?.x ?? -1), Float(trim.badge?.y ?? 0), Float(trim.lights?.x ?? -1), Float(trim.lights?.y ?? 0)))
        let geometry = wells.map { "\($0.minX),\($0.minY),\($0.width),\($0.height)" }.joined(separator: ";")
        return BeigeJob(key: "beige-case/\(geometry)/\(theme.cacheKey)/\(top)/\(size.width)/\(size.height)/\(scale)",
                        surface: .housing(box, wells.map { SIMD4(Float($0.minX), Float($0.minY), Float($0.width), Float($0.height)) }),
                        size: size, scale: scale)
    }

    /// Jobs put off by `beigeBatch`; nil outside one.
    private static var batch: [String: BeigeJob]?

    /// Nil when the GPU refuses the work, or while a batch puts it off. Whoever asked asks again.
    static func beigeImage(_ job: BeigeJob) -> UIImage? {
        if let existing = cache.object(forKey: job.key as NSString) { return existing }
        if batch != nil { batch?[job.key] = job; return nil }
        return beigeBake([job])[job.key]
    }

    /// Renders every image `body` finds missing in one trip to the GPU, so a new
    /// keyboard waits once and not for every cap. True if there were any.
    static func beigeBatch(_ body: () -> Void) -> Bool {
        guard batch == nil else { body(); return false }
        batch = [:]
        body()
        let jobs = batch ?? [:]
        batch = nil
        return !beigeBake(Array(jobs.values)).isEmpty
    }

    private static func beigeBake(_ jobs: [BeigeJob]) -> [String: UIImage] {
        guard !jobs.isEmpty, let images = BeigeBaker.shared?.images(jobs) else { return [:] }
        for (key, image) in images {
            cache.setObject(image, forKey: key as NSString, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
        }
        return images
    }

    /// The openings in the case: caps standing side by side share one, a hair
    /// wider than they are, and rows that touch open into each other.
    static func beigeWells(_ rows: [[CGRect]]) -> [CGRect] {
        // The detached keyboard's footer keys belong to the last row but stand below it.
        let levels = rows.flatMap { row in
            Dictionary(grouping: row.filter { $0.width > 6 && $0.height > 6 }) { $0.midY.rounded() }.sorted { $0.key < $1.key }.map(\.value)
        }
        let runs = levels.map { row in
            row.map { $0.insetBy(dx: -2.1, dy: -2.1) }.sorted { $0.minX < $1.minX }
                .reduce(into: [CGRect]()) { runs, rect in
                    if let last = runs.last, rect.minX - last.maxX < 4 { runs[runs.count - 1] = last.union(rect) } else { runs.append(rect) }
                }
        }
        let doorways = zip(runs, runs.dropFirst()).flatMap { upper, lower in
            upper.flatMap { a in
                lower.compactMap { b -> CGRect? in
                    let left = max(a.minX, b.minX), right = min(a.maxX, b.maxX)
                    guard right - left > 20, abs(b.minY - a.maxY) < 1 else { return nil }
                    return CGRect(x: left + 4, y: a.maxY - 6, width: right - left - 8, height: 12)
                }
            }
        }
        return runs.flatMap { $0 } + doorways
    }

    /// How far a cap at `x` leans out from the middle, in steps so caps can share images.
    static func beigeLean(x: CGFloat, width: CGFloat, scale: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let step = 2 / max(1, scale)
        return (min(1, max(-1, 2 * x / width - 1)) * 1.5 / step).rounded() * step
    }

    /// Where the badge and the two status lights go: the case's bare corners
    /// beside the last row, the strip below it, or the shoulders of a shorter
    /// row. Neither where there is no room.
    struct BeigeTrim {
        var badge: CGPoint?
        /// Between the power light and the activity light, which sit 4 points above and below.
        var lights: CGPoint?

        init(size: CGSize, wells: [CGRect]) {
            // The low openings are only passages between rows.
            let rows = Dictionary(grouping: wells.filter { $0.height > 20 }) { $0.midY.rounded() }.values
                .compactMap { row in row.dropFirst().reduce(row.first) { $0?.union($1) } }
                .sorted { $0.maxY > $1.maxY }
            guard let last = rows.first else { return }
            func hasShoulders(_ row: CGRect) -> Bool { min(row.minX, size.width - row.maxX) >= 26 }
            let strip = size.height - last.maxY
            if !hasShoulders(last), strip >= 18 {
                let y = last.maxY + min(strip, 30) / 2
                badge = CGPoint(x: 30, y: y)
                lights = CGPoint(x: size.width - 30, y: y)
            } else if let row = rows.first(where: hasShoulders) {
                badge = CGPoint(x: row.minX - 13, y: row.midY - 3)
                lights = CGPoint(x: row.maxX + 13, y: row.midY - 3)
            } else if size.width - last.maxX >= 150 {
                // Detached, the footer's right end is free.
                lights = CGPoint(x: size.width - 30, y: last.midY)
            }
        }
    }

    /// How much darker the case gets away from the lamp, matching the shader's pool of light.
    static func beigeDim(at point: CGPoint, in size: CGSize, dark: Bool) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 0 }
        let reach = hypot((point.x / size.width - 0.3) * 0.8, point.y / size.height)
        let t = min(1, reach / 1.25), eased = t * t * (3 - 2 * t)
        return eased * (dark ? 0.20 : 0.07)
    }

    /// The amber light under the power light, lit. It covers the dark one baked into the case.
    static func beigeActivityLight(scale: CGFloat) -> UIImage? {
        image("beige-activity", size: CGSize(width: 28, height: 24), scale: scale) { c in
            let lens = UIBezierPath(roundedRect: CGRect(x: 14 - 3.6, y: 12 - 1.25, width: 7.2, height: 2.5), cornerRadius: 0.9)
            let amber = RGB(1.0, 0.62, 0.12)
            for (blur, alpha) in [(9.0, 0.55), (3.0, 0.8)] {
                c.saveGState()
                c.setShadow(offset: .zero, blur: blur, color: amber.ui.withAlphaComponent(alpha).cgColor)
                amber.ui.setFill(); lens.fill()
                c.restoreGState()
            }
            lens.addClip()
            c.translateBy(x: 14, y: 12); c.scaleBy(x: 2.6, y: 1)
            radial(c, center: .zero, radius: 1.6, colors: [RGB(1.0, 0.95, 0.74).ui, amber.ui])
        }
    }
}

extension TerminalTouchSteampunkMechanics.RGB {
    var linear: SIMD3<Float> {
        func value(_ c: Double) -> Float { Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)) }
        return SIMD3(value(r), value(g), value(b))
    }
}

/// One surface to render, and the key its image is cached under.
struct BeigeJob {
    fileprivate enum Surface { case cap(BeigeCap), housing(BeigeCase, [SIMD4<Float>]) }
    let key: String
    fileprivate let surface: Surface
    fileprivate let size: CGSize
    fileprivate let scale: CGFloat
}

/// These mirror the structs in the shader.
private struct BeigeCap { var frame, shape, skirt, face, screen, finish, mark: SIMD4<Float> }
private struct BeigeCase { var frame, shell, screen, floor, trim: SIMD4<Float> }

@MainActor
private final class BeigeBaker {
    static let shared = BeigeBaker()
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let cap: MTLComputePipelineState
    private let housing: MTLComputePipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let cap = library.makeFunction(name: "beigeCapKernel").flatMap({ try? device.makeComputePipelineState(function: $0) }),
              let housing = library.makeFunction(name: "beigeCaseKernel").flatMap({ try? device.makeComputePipelineState(function: $0) })
        else { return nil }
        self.device = device; self.queue = queue; self.cap = cap; self.housing = housing
    }

    /// Nil when the GPU refuses the work, as it does in the background.
    func images(_ jobs: [BeigeJob]) -> [String: UIImage]? {
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder(dispatchType: .concurrent) else { return nil }
        var outputs: [(job: BeigeJob, width: Int, height: Int, pixels: MTLBuffer)] = []
        for job in jobs {
            let width = Int((job.size.width * job.scale).rounded()), height = Int((job.size.height * job.scale).rounded())
            guard width > 0, height > 0, width <= 8192, height <= 8192,
                  let pixels = device.makeBuffer(length: width * height * 4, options: .storageModeShared) else { continue }
            let pipeline: MTLComputePipelineState
            switch job.surface {
            case .cap(var input):
                pipeline = cap
                encoder.setBytes(&input, length: MemoryLayout<BeigeCap>.stride, index: 1)
            case .housing(var input, let wells):
                pipeline = housing
                encoder.setBytes(&input, length: MemoryLayout<BeigeCase>.stride, index: 1)
                let wells = wells.isEmpty ? [.zero] : wells
                encoder.setBytes(wells, length: MemoryLayout<SIMD4<Float>>.stride * wells.count, index: 3)
            }
            var size = SIMD2(UInt32(width), UInt32(height))
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(pixels, offset: 0, index: 0)
            encoder.setBytes(&size, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
            let columns = pipeline.threadExecutionWidth
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup:
                MTLSize(width: columns, height: pipeline.maxTotalThreadsPerThreadgroup / columns, depth: 1))
            outputs.append((job, width, height, pixels))
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return outputs.reduce(into: [:]) { images, output in
            guard let provider = CGDataProvider(data: Data(bytes: output.pixels.contents(), count: output.pixels.length) as CFData),
                  let image = CGImage(width: output.width, height: output.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: output.width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
            images[output.job.key] = UIImage(cgImage: image, scale: output.job.scale, orientation: .up)
        }
    }
}
#endif
