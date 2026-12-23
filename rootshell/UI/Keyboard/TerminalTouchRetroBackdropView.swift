#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit
import QuartzCore

/// One noninteractive bed per keyboard for the retro styles. Neon Grid's floor
/// scrolls and its horizon flares only while typing coasts down; Circuit Board's
/// pulses and Beige Box's activity light are Core Animation.
@MainActor
final class TerminalTouchRetroBackdropView: UIView {
    private typealias Art = TerminalTouchRetroArtwork

    @MainActor
    private final class ClockTarget: NSObject {
        weak var owner: TerminalTouchRetroBackdropView?
        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.tick(link)
        }
    }
    private struct Prepared: Equatable {
        let size: CGSize
        let scale: CGFloat
        let rows: [CGRect]
        let keys: [Art.KeyLight]
        let wells: [CGRect]
        let design: Art.Design
        let accent: Art.RGB
        let theme: Art.Theme
        let solid: Bool
        let highContrast: Bool
    }

    private let bed = UIImageView()
    private let visibleBandMask = CAShapeLayer()
    private let gridSpokes = CAShapeLayer()
    private let gridRungs = CAShapeLayer()
    private let sun = CALayer()
    private let sunSlits = CAShapeLayer()
    /// Soft light over the grid; see `TerminalTouchRetroArtwork.neonHaze`.
    private let haze = UIImageView()
    private let horizonLine = CAGradientLayer()
    private let flare = CALayer()
    private var pulses: [CALayer] = []
    /// Beige Box's activity light, which flickers with the keys like a disk at work.
    private let activity = CALayer()
    private var nextPulse = 0
    private var prepared: Prepared?
    private var design = Art.Design.phosphor
    private var palette: TerminalTouchKeyboardPalette?
    private var rowBands: [CGRect] = []
    private var keyLights: [Art.KeyLight] = []
    private var wells: [CGRect] = []
    private var active = false
    private var link: CADisplayLink?
    private let clockTarget = ClockTarget()
    private var previousTick: CFTimeInterval?
    private var gridPhase = 0.0
    private var gridSpeed = 0.0
    private var sunPhase = 0.0
    /// The horizon flare's opacity at rest; typing drives it to full.
    private let restingFlare: Float = 0.55

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        clipsToBounds = true
        layer.mask = visibleBandMask
        bed.isUserInteractionEnabled = false
        addSubview(bed)
        sunSlits.fillRule = .evenOdd
        sun.mask = sunSlits
        layer.addSublayer(sun)
        for shape in [gridSpokes, gridRungs] {
            shape.strokeColor = UIColor.clear.cgColor
            shape.lineWidth = 0
            layer.addSublayer(shape)
        }
        haze.isUserInteractionEnabled = false
        addSubview(haze)
        horizonLine.startPoint = CGPoint(x: 0, y: 0.5); horizonLine.endPoint = CGPoint(x: 1, y: 0.5)
        horizonLine.locations = [0, 0.3, 0.5, 0.7, 1]
        layer.addSublayer(horizonLine)
        layer.addSublayer(flare)
        activity.opacity = 0
        layer.addSublayer(activity)
        clockTarget.owner = self
        registerForTraitChanges([UITraitDisplayScale.self, UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (self: TerminalTouchRetroBackdropView, _: UITraitCollection) in self.setNeedsLayout()
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `keys` are the typing keys that light the floor under Neon Grid; `wells`
    /// are the openings the keys stand in on Beige Box.
    func configure(design: TerminalTouchRetroArtwork.Design, palette: TerminalTouchKeyboardPalette?, rows: [CGRect],
                   keys: [TerminalTouchRetroArtwork.KeyLight] = [], wells: [CGRect] = [], active: Bool) {
        self.design = design
        self.palette = palette
        rowBands = rows.filter { !$0.isEmpty && !$0.isNull && !$0.isInfinite }
        keyLights = design == .neonGrid ? keys.filter { !$0.rect.isEmpty && !$0.rect.isNull && !$0.rect.isInfinite } : []
        self.wells = wells
        self.active = active
        if !active || !motionAllowed { stopClock() }
        setNeedsLayout()
    }

    private var highContrast: Bool {
        UIAccessibility.isDarkerSystemColorsEnabled || traitCollection.accessibilityContrast == .high
    }
    private var motionAllowed: Bool {
        active && window != nil && !isHidden && !UIAccessibility.isReduceMotionEnabled
            && !ProcessInfo.processInfo.isLowPowerModeEnabled && !highContrast
    }
    private var hierarchyVisible: Bool {
        var ancestor: UIView? = self
        while let view = ancestor {
            if view.isHidden || view.alpha < 0.01 { return false }
            ancestor = view.superview
        }
        return window?.windowScene?.activationState == .foregroundActive
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = max(1, traitCollection.displayScale)
        let theme = Art.Theme(palette: palette, traits: traitCollection)
        let accent: Art.RGB = switch design {
        case .phosphor: Art.phosphor(SettingsStore.shared.value(Settings.Keyboard.touchPhosphorColor),
                                     palette: palette, traits: traitCollection)
        case .circuitBoard: Art.Board(theme).silk
        case .neonGrid: Art.Neon.pink(dark: theme.dark)
        case .beigeBox: Art.RGB(0.36, 0.34, 0.31)
        }
        let next = Prepared(size: bounds.size, scale: scale, rows: rowBands, keys: keyLights, wells: wells, design: design, accent: accent, theme: theme,
                            solid: UIAccessibility.isReduceTransparencyEnabled, highContrast: highContrast)
        guard prepared != next, bounds.width > 1, bounds.height > 1 else { return }
        prepared = next
        stopClock()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let visible = UIBezierPath()
        for band in rowBands {
            let rect = band.intersection(bounds)
            if !rect.isNull && !rect.isEmpty { visible.append(UIBezierPath(rect: rect)) }
        }
        visibleBandMask.frame = bounds
        visibleBandMask.path = visible.cgPath
        bed.frame = bounds
        bed.image = Art.bed(size: bounds.size, scale: scale, design: design, accent: accent, rows: rowBands,
                            wells: wells, theme: theme, solid: next.solid, highContrast: next.highContrast)
        // Still without its image, the next layout asks again.
        if design == .beigeBox, bed.image == nil { prepared = nil }
        activity.isHidden = true
        if design == .beigeBox, !next.highContrast, let lights = Art.BeigeTrim(size: bounds.size, wells: wells).lights {
            activity.isHidden = false
            activity.contents = Art.beigeActivityLight(scale: scale)?.cgImage
            activity.contentsScale = scale
            activity.bounds = CGRect(x: 0, y: 0, width: 28, height: 24)
            activity.position = CGPoint(x: lights.x, y: lights.y + 4)
        }
        let neon = design == .neonGrid && !next.highContrast
        for layer in [sun, gridSpokes, gridRungs, haze.layer, horizonLine, flare] { layer.isHidden = !neon }
        if neon {
            let scene = Art.NeonScene(rows: rowBands, size: bounds.size)
            sun.frame = scene.sunFrame
            sun.contents = Art.neonSun(scale: scale, scene: scene, dark: theme.dark)?.cgImage
            sun.contentsScale = scale
            sunSlits.frame = sun.bounds
            sunSlits.path = Art.neonSunBands(scene: scene, phase: sunPhase)
            gridSpokes.frame = bounds; gridRungs.frame = bounds
            // Violet sits between the pink and cyan tubes, so the floor recedes behind both.
            let grid = theme.dark ? Art.RGB(0.80, 0.34, 1.0) : Art.RGB(0.74, 0.30, 0.86)
            gridSpokes.fillColor = grid.ui.withAlphaComponent(theme.dark ? 0.62 : 0.4).cgColor
            gridRungs.fillColor = grid.ui.withAlphaComponent(theme.dark ? 0.56 : 0.36).cgColor
            gridSpokes.path = spokesPath()
            gridRungs.path = rungsPath()
            haze.frame = bounds
            haze.image = Art.neonHaze(size: bounds.size, rows: rowBands, keys: keyLights, theme: theme, solid: next.solid)
            let pink = Art.Neon.pink(dark: theme.dark)
            let hot = theme.dark ? Art.RGB(1.0, 0.90, 0.86) : Art.RGB(1, 1, 1)
            horizonLine.frame = CGRect(x: 0, y: scene.horizon - 0.5, width: bounds.width, height: 1)
            horizonLine.colors = [pink.ui.withAlphaComponent(0.3), pink.mix(hot, 0.35).ui.withAlphaComponent(0.9), hot.ui,
                                  pink.mix(hot, 0.35).ui.withAlphaComponent(0.9), pink.ui.withAlphaComponent(0.3)].map(\.cgColor)
            flare.contents = Art.neonFlare(scale: scale, dark: theme.dark)?.cgImage
            flare.contentsScale = scale
            flare.bounds = CGRect(x: 0, y: 0, width: min(bounds.width, scene.chord * 4.4), height: 12)
            flare.position = CGPoint(x: scene.sun.x, y: scene.horizon)
            flare.opacity = restingFlare
        } else {
            gridSpokes.path = nil; gridRungs.path = nil; haze.image = nil; flare.contents = nil; sun.contents = nil
        }
        pulses.forEach { $0.removeFromSuperlayer() }; pulses.removeAll()
        if design == .circuitBoard && !next.highContrast {
            let dot = Art.pulse(scale: scale, color: accent)?.cgImage
            for _ in 0..<8 {
                let pulse = CALayer()
                pulse.bounds = CGRect(x: 0, y: 0, width: 14, height: 14)
                pulse.contents = dot; pulse.contentsScale = scale; pulse.opacity = 0
                layer.addSublayer(pulse); pulses.append(pulse)
            }
        }
        CATransaction.commit()
    }

    /// Contact, not successful input: never dispatches or delays a key.
    func strike(from source: TerminalTouchKeycap) {
        guard active, source.window === window, window != nil, bounds.width > 1, hierarchyVisible,
              !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled, !highContrast else { return }
        let rect = source.convert(source.bounds, to: self)
        guard bounds.intersects(rect), rect.midX.isFinite else { return }
        switch design {
        case .neonGrid:
            gridSpeed = min(5, gridSpeed + 1.4)
            startClock()
        case .circuitBoard:
            firePulse(from: rect)
        case .beigeBox:
            flickerActivity()
        case .phosphor:
            break
        }
    }

    func resetContactFeedback() {
        stopClock()
        pulses.forEach { $0.removeAllAnimations(); $0.opacity = 0 }
        activity.removeAllAnimations()
    }

    // MARK: Beige Box

    private func flickerActivity() {
        guard !activity.isHidden else { return }
        let flicker = CAKeyframeAnimation(keyPath: "opacity")
        flicker.values = [1, 0.25, 0.9, 0.9, 0]
        flicker.keyTimes = [0, 0.25, 0.4, 0.6, 1]
        flicker.duration = 0.22
        activity.add(flicker, forKey: "retro.activity")
    }

    // MARK: Circuit Board

    private func firePulse(from rect: CGRect) {
        guard !pulses.isEmpty else { return }
        let band = rowBands.first { $0.minY <= rect.midY && rect.midY <= $0.maxY } ?? rowBands.last
        guard let band else { return }
        let bus = band.maxY - 1
        let exit: CGFloat = rect.midX < bounds.midX ? -8 : bounds.width + 8
        let path = UIBezierPath()
        path.move(to: CGPoint(x: rect.midX, y: min(bus, rect.maxY - 6)))
        path.addLine(to: CGPoint(x: rect.midX, y: bus))
        path.addLine(to: CGPoint(x: exit, y: bus))
        let distance = abs(bus - rect.maxY) + abs(exit - rect.midX)
        let pulse = pulses[nextPulse]
        nextPulse = (nextPulse + 1) % pulses.count
        let travel = CAKeyframeAnimation(keyPath: "position")
        travel.path = path.cgPath
        travel.calculationMode = .paced
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.08, 0.75, 1]
        let group = CAAnimationGroup()
        group.animations = [travel, fade]
        group.duration = min(0.5, max(0.18, distance / 700))
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        pulse.removeAllAnimations()
        pulse.add(group, forKey: "retro.pulse")
    }

    // MARK: Neon Grid

    private var horizon: CGFloat { Art.neonHorizon(rows: rowBands, height: bounds.height) }

    /// Spokes are slivers that widen toward the viewer, as lines on a floor do.
    private func spokesPath() -> CGPath {
        let path = UIBezierPath()
        let vanishing = CGPoint(x: bounds.midX, y: horizon)
        let spacing = max(24, bounds.width / 9) * 2.2
        for index in -12...12 {
            let x = bounds.midX + CGFloat(index) * spacing
            path.move(to: vanishing)
            path.addLine(to: CGPoint(x: x - 0.9, y: bounds.maxY))
            path.addLine(to: CGPoint(x: x + 0.9, y: bounds.maxY))
            path.close()
        }
        return path.cgPath
    }

    /// Rungs sit at depths z = k + 1 - phase and project to horizon + floor / z,
    /// thinning with distance.
    private func rungsPath() -> CGPath {
        let path = UIBezierPath()
        let floor = bounds.maxY - horizon
        guard floor > 1 else { return path.cgPath }
        for k in 0..<16 {
            let z = Double(k) + 1 - gridPhase
            guard z > 0.35 else { continue }
            let y = horizon + floor * CGFloat(0.55 / z)
            guard y <= bounds.maxY else { continue }
            let weight = min(1.5, max(0.4, CGFloat(1.0 / z)))
            path.append(UIBezierPath(rect: CGRect(x: 0, y: y - weight / 2, width: bounds.width, height: weight)))
        }
        return path.cgPath
    }

    private func startClock() {
        guard link == nil, motionAllowed, hierarchyVisible else { return }
        previousTick = nil
        let clock = CADisplayLink(target: clockTarget, selector: #selector(ClockTarget.tick(_:)))
        clock.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        clock.add(to: .main, forMode: .common)
        link = clock
    }

    private func stopClock() {
        link?.invalidate(); link = nil; previousTick = nil
        gridSpeed = 0
        guard flare.opacity != restingFlare else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        flare.opacity = restingFlare
        CATransaction.commit()
    }

    private func tick(_ link: CADisplayLink) {
        guard motionAllowed, hierarchyVisible else { stopClock(); return }
        let dt = previousTick.map { min(1.0 / 15.0, max(0, link.timestamp - $0)) } ?? 0
        previousTick = link.timestamp
        gridPhase = (gridPhase + gridSpeed * dt).truncatingRemainder(dividingBy: 1)
        // The sun's slits sink far slower than the floor rushes past.
        sunPhase = (sunPhase + gridSpeed * dt * 0.22).truncatingRemainder(dividingBy: 1)
        gridSpeed *= exp(-2.6 * dt)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        gridRungs.path = rungsPath()
        sunSlits.path = Art.neonSunBands(scene: Art.NeonScene(rows: rowBands, size: bounds.size), phase: sunPhase)
        flare.opacity = restingFlare + (1 - restingFlare) * Float(min(1, gridSpeed / 2.5))
        CATransaction.commit()
        if gridSpeed < 0.02 { stopClock() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { resetContactFeedback() } else { setNeedsLayout() }
    }
}
#endif
