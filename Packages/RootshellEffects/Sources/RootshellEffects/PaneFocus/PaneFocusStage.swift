import Metal
import QuartzCore
import UIKit

/// One pane's part in a focus change, in the host view's coordinates.
public struct PaneFocusPane {
    public var frame: CGRect
    public var cornerRadius: CGFloat
    public var background: UIColor
    /// The layer whose `contents` is the pane's live picture. Panes without
    /// one get a sheen where the effect would have redrawn them.
    public var picture: CALayer?
    /// Where that picture sits, when the pane's outline is larger than it.
    public var pictureFrame: CGRect
    /// Whether the pane floats over tiled ones.
    public var isRaised: Bool

    public init(frame: CGRect, cornerRadius: CGFloat, background: UIColor, picture: CALayer?,
                pictureFrame: CGRect? = nil, isRaised: Bool = false) {
        self.frame = frame
        self.pictureFrame = pictureFrame ?? frame
        self.isRaised = isRaised
        self.cornerRadius = cornerRadius
        self.background = background
        self.picture = picture
    }
}

public struct PaneFocusChange {
    public var from: PaneFocusPane
    public var to: PaneFocusPane
    /// Where a finger or pointer moved the focus, in the host's coordinates.
    public var touch: CGPoint?
    public var tint: UIColor

    public init(from: PaneFocusPane, to: PaneFocusPane, touch: CGPoint?, tint: UIColor) {
        self.from = from
        self.to = to
        self.touch = touch
        self.tint = tint
    }
}

/// Plays focus effects over one split layout. A new change replaces the
/// running one at once, so quick switching never queues.
public final class PaneFocusStage {
    /// Puts a light view at its place in the host, over floating panes when
    /// `isRaised`. Called again on `layout`.
    public var place: ((_ light: UIView, _ isRaised: Bool) -> Void)?

    private var pictures: [PaneFocusPicturePlayer] = []
    private var lights: [(view: PaneFocusLightView, isRaised: Bool)] = []
    private nonisolated(unsafe) var closings: [NSObjectProtocol] = []
    private let drawProhibited: @Sendable () -> Bool

    public init(drawProhibited: @escaping @Sendable () -> Bool) {
        self.drawProhibited = drawProhibited
    }

    // Running effects end by themselves and put their panes back.
    deinit {
        for closing in closings { NotificationCenter.default.removeObserver(closing) }
    }

    /// Compiles an effect's programs ahead of its first use.
    public static func warm(_ effect: PaneFocusEffect) {
        guard effect != .off else { return }
        PaneFocusAssets.shared?.warm(effect)
    }

    /// True when anything plays.
    @discardableResult
    public func play(_ effect: PaneFocusEffect, moment: PaneFocusMoment, strength: PaneFocusStrength,
                     change: PaneFocusChange, in host: UIView, maximumFrameRate: Float) -> Bool {
        guard effect != .off, !drawProhibited(), let assets = PaneFocusAssets.shared,
              let scene = host.window?.windowScene, scene.activationState == .foregroundActive,
              min(change.from.frame.width, change.from.frame.height, change.to.frame.width, change.to.frame.height) >= 8
        else { return false }

        // Both run in one transaction, so a replaced picture never shows between them.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        stop(fading: true)

        let path = PaneFocusPath(from: change.from.frame, to: change.to.frame)
        let touch = change.touch.flatMap { change.to.frame.contains($0) ? $0 : nil }
        let seed = Float.random(in: 0..<256)
        let tint = Self.components(change.tint, in: host.traitCollection)
        var standIn = SIMD2<Float>.zero

        if effect.redrawsPicture {
            for gaining in [false, true] where gaining ? moment.playsGain : moment.playsLoss {
                let pane = gaining ? change.to : change.from
                let origin = gaining ? (touch ?? path.entry) : path.exit
                var uniforms = PaneFocusPictureUniforms()
                uniforms.seed = seed
                uniforms.origin = SIMD2(Float(origin.x - pane.pictureFrame.minX), Float(origin.y - pane.pictureFrame.minY))
                uniforms.direction = path.direction
                uniforms.strength = strength.level
                uniforms.gaining = gaining ? 1 : 0
                uniforms.touched = gaining && touch != nil ? 1 : 0
                uniforms.tint = tint
                uniforms.paper = Self.components(pane.background, in: host.traitCollection)
                if let picture = pane.picture,
                   let player = PaneFocusPicturePlayer(
                    effect: effect, source: picture, uniforms: uniforms, assets: assets,
                    frameRate: maximumFrameRate, drawProhibited: drawProhibited) {
                    player.onFinish = { [weak self, weak player] in self?.pictures.removeAll { $0 === player } }
                    pictures.append(player)
                } else {
                    standIn[gaining ? 1 : 0] = 1
                }
            }
        }

        let standsIn = standIn != .zero
        if effect.drawsLight || standsIn {
            let area = Self.area(from: change.from.frame, to: change.to.frame, in: host)
            var uniforms = PaneFocusLightUniforms()
            uniforms.seed = seed
            uniforms.follow(from: change.from.frame, to: change.to.frame, touch: touch, in: area)
            uniforms.radius = SIMD2(Float(change.from.cornerRadius), Float(change.to.cornerRadius))
            uniforms.plays = SIMD2(moment.playsLoss ? 1 : 0, moment.playsGain ? 1 : 0)
            uniforms.standIn = standIn
            uniforms.tint = tint
            uniforms.paper = Self.components(change.to.background, in: host.traitCollection)
            uniforms.strength = strength.level
            uniforms.iridescent = effect == .foil ? 1 : 0
            let smallest = min(change.from.frame.width, change.from.frame.height,
                               change.to.frame.width, change.to.frame.height)
            // Smoke has no hard edges: a pixel per point is plenty, except in a small preview.
            let scale = effect == .smoke && !standsIn
                ? min(host.traitCollection.displayScale, max(1, 340 / smallest)) : host.traitCollection.displayScale
            func addLight(_ uniforms: PaneFocusLightUniforms, isRaised: Bool) {
                guard effect.drawsLight(losing: uniforms.plays.x > 0, gaining: uniforms.plays.y > 0) || uniforms.standIn != .zero,
                      let program = PaneFocusLightScene(assets: assets, effect: effect, standsIn: uniforms.standIn != .zero)
                else { return }
                let view = PaneFocusLightView(
                    scene: program, uniforms: uniforms, assets: assets, scale: scale, area: area, touch: touch,
                    duration: effect.lightDuration, frameRate: maximumFrameRate, drawProhibited: drawProhibited)
                view.onFinish = { [weak self, weak view] in self?.lights.removeAll { $0.view === view } }
                if let place { place(view, isRaised) } else { host.addSubview(view) }
                lights.append((view, isRaised))
                view.start()
            }
            if change.from.isRaised == change.to.isRaised {
                addLight(uniforms, isRaised: change.to.isRaised)
            } else {
                // Each side at its own depth, so a floating card hides the tiled pane's light.
                for (mask, pane) in [(SIMD2<Float>(1, 0), change.from), (SIMD2(0, 1), change.to)] {
                    var part = uniforms
                    part.plays *= mask
                    part.standIn *= mask
                    addLight(part, isRaised: pane.isRaised)
                }
            }
        }

        guard !pictures.isEmpty || !lights.isEmpty else { return false }
        // A lock can arrive as either one.
        let ends: [(Notification.Name, Any?)] = [
            (UIScene.willDeactivateNotification, scene), (UIApplication.protectedDataWillBecomeUnavailableNotification, nil),
        ]
        closings = ends.map { name, object in
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        }
        return true
    }

    /// Keeps the light above the panes after the host reorders its views.
    public func layout() {
        for light in lights { place?(light.view, light.isRaised) }
    }

    /// Puts every pane back as it was.
    public func stop() { stop(fading: false) }

    /// Moves the light with panes the host has just resized, a keyboard coming up
    /// included. Pictures follow their panes on their own.
    public func follow(from: CGRect, to: CGRect, in host: UIView) {
        let area = Self.area(from: from, to: to, in: host)
        for light in lights { light.view.follow(from: from, to: to, in: area) }
    }

    /// For a layout that no longer shows both panes.
    public func dismissLight() { dismissLights(fading: true) }

    /// Smoke and sparks stray past the panes, but never past the layout.
    private static func area(from: CGRect, to: CGRect, in host: UIView) -> CGRect {
        from.union(to).insetBy(dx: -96, dy: -96).intersection(host.bounds).integral
    }

    private func dismissLights(fading: Bool) {
        let views = lights.map(\.view)
        lights = []
        views.forEach { $0.dismiss(fading: fading) }
    }

    private func stop(fading: Bool) {
        for closing in closings { NotificationCenter.default.removeObserver(closing) }
        closings = []
        let players = pictures
        pictures = []
        players.forEach { $0.finish() }
        dismissLights(fading: fading)
    }

    /// Encoded sRGB, with its luma in w.
    private static func components(_ color: UIColor, in traits: UITraitCollection) -> SIMD4<Float> {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let c = SIMD3(Float(red), Float(green), Float(blue)).clamped(lowerBound: .zero, upperBound: .one)
        return SIMD4(c, c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722)
    }
}

/// The transparent layer an effect draws its smoke, sparks and marks on.
private final class PaneFocusLightView: UIView {
    var onFinish: (() -> Void)?

    private let metal = CAMetalLayer()
    private let scale: CGFloat
    private let touch: CGPoint?
    private let state: State
    private var playback: PaneFocusPlayback?

    /// Handed from the main thread to the render thread.
    private nonisolated final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: PaneFocusLightUniforms
        init(_ uniforms: PaneFocusLightUniforms) { stored = uniforms }
        var uniforms: PaneFocusLightUniforms {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    init(scene: PaneFocusLightScene, uniforms: PaneFocusLightUniforms, assets: PaneFocusAssets, scale: CGFloat,
         area: CGRect, touch: CGPoint?, duration: Float, frameRate: Float, drawProhibited: @escaping @Sendable () -> Bool) {
        self.scale = scale
        self.touch = touch
        var uniforms = uniforms
        uniforms.scale = Float(scale)
        let state = State(uniforms)
        self.state = state
        super.init(frame: area)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        metal.actions = PaneFocusPicturePlayer.still
        metal.device = assets.device
        metal.pixelFormat = PaneFocusLightScene.format
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = false
        metal.framebufferOnly = true
        metal.contentsScale = scale
        metal.contentsGravity = .topLeft
        layer.addSublayer(metal)
        fitLayer()
        playback = PaneFocusPlayback(
            layer: metal, queue: assets.queue, duration: duration, frameRate: frameRate, drawProhibited: drawProhibited,
            render: { command, target, time in
                var u = state.uniforms
                u.time = time
                return scene.encode(command, target: target, uniforms: u)
            },
            onEnd: { [weak self] in self?.dismiss(fading: false) })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func start() { playback?.start() }

    func follow(from: CGRect, to: CGRect, in area: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = area
        fitLayer()
        CATransaction.commit()
        state.uniforms.follow(from: from, to: to, touch: touch, in: area)
    }

    private func fitLayer() {
        metal.frame = bounds
        metal.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    }

    func dismiss(fading: Bool) {
        onFinish?()
        onFinish = nil
        guard fading, window != nil else {
            playback?.cancel()
            removeFromSuperview()
            return
        }
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState]) {
            self.alpha = 0
        } completion: { _ in
            self.playback?.cancel()
            self.removeFromSuperview()
        }
    }
}

extension PaneFocusLightUniforms {
    /// Takes both panes and the way between them, all in the host's
    /// coordinates, into those of the light's own `area`.
    nonisolated mutating func follow(from: CGRect, to: CGRect, touch: CGPoint?, in area: CGRect) {
        func rect(_ frame: CGRect) -> SIMD4<Float> {
            SIMD4(Float(frame.minX - area.minX), Float(frame.minY - area.minY), Float(frame.width), Float(frame.height))
        }
        func point(_ point: CGPoint) -> SIMD2<Float> { SIMD2(Float(point.x - area.minX), Float(point.y - area.minY)) }
        let path = PaneFocusPath(from: from, to: to)
        self.from = rect(from)
        self.to = rect(to)
        direction = path.direction
        exit = point(path.exit)
        entry = point(touch ?? path.entry)
        touched = touch == nil ? 0 : 1
    }
}
