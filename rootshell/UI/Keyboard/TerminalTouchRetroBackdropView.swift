#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit
import QuartzCore

/// One noninteractive bed per keyboard for the retro styles. Neon Grid's is a
/// live scene; Circuit Board's pulses and Beige Box's activity light are Core
/// Animation.
@MainActor
final class TerminalTouchRetroBackdropView: UIView {
    private typealias Art = TerminalTouchRetroArtwork

    private struct Prepared: Equatable {
        let size: CGSize
        let scale: CGFloat
        let rows: [CGRect]
        let wells: [CGRect]
        let design: Art.Design
        let accent: Art.RGB
        let theme: Art.Theme
        let solid: Bool
        let highContrast: Bool
    }

    private let bed = UIImageView()
    private let visibleBandMask = CAShapeLayer()
    private var neon: NeonGridSurfaceView?
    private var pulses: [CALayer] = []
    /// Beige Box's activity light, which flickers on with a key and stays lit while one is down.
    private let activity = CALayer()
    private var held: Set<ObjectIdentifier> = []
    private var nextPulse = 0
    private var prepared: Prepared?
    private var design = Art.Design.phosphor
    private var palette: TerminalTouchKeyboardPalette?
    private var rowBands: [CGRect] = []
    private var keyLights: [Art.KeyLight] = []
    private var wells: [CGRect] = []
    private var active = false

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
        activity.opacity = 0
        layer.addSublayer(activity)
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
        if !active || !motionAllowed { neon?.halt() }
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
        if showNeon(theme: theme, scale: scale) { return }
        let next = Prepared(size: bounds.size, scale: scale, rows: rowBands, wells: wells, design: design, accent: accent, theme: theme,
                            solid: UIAccessibility.isReduceTransparencyEnabled, highContrast: highContrast)
        guard prepared != next, bounds.width > 1, bounds.height > 1 else { return }
        prepared = next
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let visible = UIBezierPath()
        for band in rowBands {
            let rect = band.intersection(bounds)
            if !rect.isNull && !rect.isEmpty { visible.append(UIBezierPath(rect: rect)) }
        }
        layer.mask = visibleBandMask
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

    /// False when this isn't Neon Grid, or its world can't or shouldn't be shown.
    private func showNeon(theme: Art.Theme, scale: CGFloat) -> Bool {
        guard design == .neonGrid, !highContrast, bounds.width > 1, bounds.height > 1,
              let neon = neon ?? NeonGridGPU.shared.map(NeonGridSurfaceView.init) else {
            neon?.removeFromSuperview()
            neon = nil
            return false
        }
        if self.neon == nil {
            neon.allowsMotion = { [weak self] in self.map { $0.motionAllowed && $0.hierarchyVisible } ?? false }
            addSubview(neon)
            self.neon = neon
            prepared = nil
            bed.image = nil
            activity.isHidden = true
            pulses.forEach { $0.removeFromSuperlayer() }; pulses.removeAll()
            // The scene leaves gaps between bands clear itself; a mask would cost every frame.
            layer.mask = nil
        }
        neon.frame = bounds
        neon.show(NeonGridPlan(size: bounds.size, scale: scale, bands: rowBands, keys: keyLights, theme: theme,
                               solid: UIAccessibility.isReduceTransparencyEnabled, brightness: Art.Neon.brightness))
        return true
    }

    /// Contact, not successful input: never dispatches or delays a key.
    func strike(from source: TerminalTouchKeycap) {
        guard source.window === window, bounds.width > 1, motionAllowed, hierarchyVisible else { return }
        let rect = source.convert(source.bounds, to: self)
        guard bounds.intersects(rect), rect.midX.isFinite else { return }
        switch design {
        case .neonGrid:
            guard let neon, let plan = neon.plan, let cap = source as? TerminalTouchRetroKeycap else { return }
            let light = cap.floorLight
            let kind: NeonGridMotion.Kind = switch cap.key.action {
            case .key("\r"): .enter
            case .key("\u{7f}"): .erase
            default: .letter
            }
            neon.strike(plan.press(id: Int(bitPattern: ObjectIdentifier(source)),
                                   light: .init(rect: light.rect.offsetBy(dx: rect.minX - source.frame.minX, dy: rect.minY - source.frame.minY),
                                                tone: light.tone), kind: kind))
        case .circuitBoard:
            firePulse(from: rect)
        case .beigeBox:
            light(for: source)
        case .phosphor:
            break
        }
    }

    /// The key came back up. Safe to call for a key that never struck.
    func lift(_ source: TerminalTouchKeycap) {
        neon?.lift(Int(bitPattern: ObjectIdentifier(source)))
        guard held.remove(ObjectIdentifier(source)) != nil, held.isEmpty else { return }
        setActivity(0, values: [Self.lit, 0], duration: 0.1)
    }

    func resetContactFeedback() {
        neon?.liftAll()
        pulses.forEach { $0.removeAllAnimations(); $0.opacity = 0 }
        held.removeAll()
        setActivity(0)
    }

    // MARK: Beige Box

    private static let lit: Float = 0.9

    private func light(for source: TerminalTouchKeycap) {
        guard !activity.isHidden else { return }
        held.insert(ObjectIdentifier(source))
        setActivity(Self.lit, values: [1, 0.25, Self.lit], duration: 0.09)
    }

    private func setActivity(_ level: Float, values: [Float] = [], duration: TimeInterval = 0) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        activity.opacity = level
        activity.removeAllAnimations()
        if !values.isEmpty {
            let change = CAKeyframeAnimation(keyPath: "opacity")
            change.values = values
            change.duration = duration
            activity.add(change, forKey: "retro.activity")
        }
        CATransaction.commit()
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

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { resetContactFeedback() } else { setNeedsLayout() }
    }
}
#endif
