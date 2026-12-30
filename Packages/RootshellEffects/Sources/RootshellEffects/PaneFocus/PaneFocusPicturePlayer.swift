import IOSurface
import Metal
import QuartzCore
import UIKit

/// Turns whatever a pane's picture layer holds into a texture: the terminal's
/// live IOSurface, or a plain image in the settings preview.
final class PaneFocusPictureSource {
    struct Frame {
        let texture: MTLTexture
        let colorSpace: CGColorSpace?
        var isExtended: Bool { texture.pixelFormat == .rgba16Float }
    }

    private let device: MTLDevice
    /// The renderer cycles through a few surfaces; each keeps one texture.
    private var surfaces: [IOSurfaceID: Frame] = [:]
    private var image: (CGImage, Frame)?

    init(device: MTLDevice) { self.device = device }

    func frame(from contents: Any?) -> Frame? {
        guard let contents else { return nil }
        let object = contents as CFTypeRef
        if CFGetTypeID(object) == IOSurfaceGetTypeID() {
            return frame(from: unsafeBitCast(object, to: IOSurfaceRef.self))
        }
        if CFGetTypeID(object) == CGImage.typeID {
            return frame(from: unsafeBitCast(object, to: CGImage.self))
        }
        return nil
    }

    private func frame(from surface: IOSurfaceRef) -> Frame? {
        let id = IOSurfaceGetID(surface), width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface)
        // IDs are reused once a surface is gone, so check it is still the same one.
        if let cached = surfaces[id], cached.texture.iosurface === surface { return cached }
        let format: MTLPixelFormat
        switch IOSurfaceGetPixelFormat(surface) {
        case 0x4247_5241: format = .bgra8Unorm // BGRA
        case 0x5247_6841: format = .rgba16Float // RGhA
        default: return nil
        }
        guard width > 0, height > 0 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else { return nil }
        let space = IOSurfaceCopyValue(surface, kIOSurfaceColorSpace).flatMap { CGColorSpace(propertyListPlist: $0) }
        let frame = Frame(texture: texture, colorSpace: space)
        if surfaces.count >= 8 { surfaces.removeAll() }
        surfaces[id] = frame
        return frame
    }

    private func frame(from picture: CGImage) -> Frame? {
        if let image, image.0 === picture { return image.1 }
        let width = picture.width, height = picture.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let pixels = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
              let data = pixels.data, let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        pixels.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        let frame = Frame(texture: texture, colorSpace: space)
        image = (picture, frame)
        return frame
    }
}

/// Stands in for one terminal's renderer layer while an effect bends its
/// picture. It sits beside that layer, so the pane's dimming, corners and
/// translucency apply to it unchanged, and it follows the live frames, so
/// typing and output never pause. The real layer returns when it ends.
final class PaneFocusPicturePlayer {
    /// Runs once, however the effect ends.
    var onFinish: (() -> Void)?

    private weak var source: CALayer?
    /// Resizing a Metal layer marks its parent for layout; this one absorbs that.
    private let holder = CALayer()
    private let metal = CAMetalLayer()
    private let pictures: PaneFocusPictureSource
    private let current: CurrentFrame
    private let format: MTLPixelFormat
    private var playback: PaneFocusPlayback?
    private var link: CADisplayLink?
    private let deadline = CACurrentMediaTime() + 1.5
    private var hasStarted = false
    private var hasFinished = false

    /// The live frame, handed from the main thread to the render thread.
    private nonisolated final class CurrentFrame: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MTLTexture
        init(_ texture: MTLTexture) { stored = texture }
        var texture: MTLTexture {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// Nil when the layer is hidden or holds no picture this can draw; nothing has changed then.
    init?(effect: PaneFocusEffect, source: CALayer, uniforms: PaneFocusPictureUniforms, assets: PaneFocusAssets,
          frameRate: Float, drawProhibited: @escaping @Sendable () -> Bool) {
        pictures = PaneFocusPictureSource(device: assets.device)
        guard !source.isHidden, let parent = source.superlayer, let frame = pictures.frame(from: source.contents),
              let scene = PaneFocusPictureScene(assets: assets, effect: effect, format: frame.texture.pixelFormat)
        else { return nil }
        self.source = source
        format = frame.texture.pixelFormat
        let current = CurrentFrame(frame.texture)
        self.current = current

        holder.name = "Pane focus picture"
        holder.actions = Self.still
        metal.actions = Self.still
        metal.device = assets.device
        metal.pixelFormat = format
        metal.colorspace = frame.colorSpace
        metal.framebufferOnly = true
        metal.isOpaque = false
        #if !os(visionOS)
        metal.wantsExtendedDynamicRangeContent = frame.isExtended
        #endif
        if #available(iOS 26.0, macCatalyst 26.0, visionOS 26.0, *) {
            metal.preferredDynamicRange = source.preferredDynamicRange
        }
        holder.addSublayer(metal)

        var uniforms = uniforms
        uniforms.scale = Float(source.contentsScale)
        uniforms.extended = frame.isExtended ? 1 : 0
        let base = uniforms
        let playback = PaneFocusPlayback(
            layer: metal, queue: assets.queue, duration: PaneFocusEffect.pictureDuration, frameRate: frameRate,
            drawProhibited: drawProhibited,
            render: { command, target, time in
                let texture = current.texture
                // Between a resize and the next drawable the sizes disagree; wait for them to match.
                guard texture.width == target.width, texture.height == target.height else { return false }
                var u = base
                u.time = time
                return scene.encode(command, source: texture, target: target, uniforms: u)
            },
            onEnd: { [weak self] in self?.finish() })
        self.playback = playback

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        follow(source, size: frame.texture)
        parent.insertSublayer(holder, above: source)
        // The first frame is the untouched picture, so this swap is invisible.
        guard playback.presentFirstFrame() else {
            holder.removeFromSuperlayer()
            return nil
        }
        source.opacity = 0

        let link = CADisplayLink(target: Tick(self), selector: #selector(Tick.tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Puts the real layer back. Safe to call at any time.
    func finish() {
        guard !hasFinished else { return }
        hasFinished = true
        playback?.cancel()
        link?.invalidate()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        source?.opacity = 1
        holder.removeFromSuperlayer()
        CATransaction.commit()
        onFinish?()
    }

    private func follow(_ source: CALayer, size: MTLTexture) {
        let pixels = CGSize(width: size.width, height: size.height)
        if holder.frame != source.frame { holder.frame = source.frame }
        if metal.frame != holder.bounds { metal.frame = holder.bounds }
        if metal.contentsScale != source.contentsScale { metal.contentsScale = source.contentsScale }
        // A surface that lags a resize stays pinned the way the real layer pins it.
        if metal.contentsGravity != source.contentsGravity { metal.contentsGravity = source.contentsGravity }
        if holder.isGeometryFlipped != source.isGeometryFlipped { holder.isGeometryFlipped = source.isGeometryFlipped }
        if metal.drawableSize != pixels { metal.drawableSize = pixels }
    }

    /// Once a display frame, on the main thread.
    func step() {
        guard CACurrentMediaTime() < deadline, let source, !source.isHidden, source.superlayer != nil, holder.superlayer === source.superlayer,
              let frame = pictures.frame(from: source.contents), frame.texture.pixelFormat == format
        else { return finish() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        current.texture = frame.texture
        follow(source, size: frame.texture)
        if !hasStarted {
            // The first frame is on screen, so later ones can come from the render thread.
            hasStarted = true
            metal.presentsWithTransaction = false
            playback?.start()
        }
        CATransaction.commit()
    }

    static let still: [String: any CAAction] = Dictionary(uniqueKeysWithValues:
        ["bounds", "position", "contents", "contentsScale", "opacity", "hidden", "sublayers", "onOrderIn", "onOrderOut"]
            .map { ($0, NSNull()) })

    /// Keeps the player alive until it has put the real layer back, whoever lets go of it.
    private final class Tick: NSObject {
        let player: PaneFocusPicturePlayer
        init(_ player: PaneFocusPicturePlayer) { self.player = player }
        @objc func tick() { player.step() }
    }
}
