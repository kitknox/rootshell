#if !os(visionOS) && !targetEnvironment(macCatalyst)
import QuartzCore
import UIKit

/// A keycap that travels. Its picture slides inside the opening it stands in,
/// which hides the part of its front that has gone below the deck, and the
/// legend rides on top.
final class TerminalTouchMechanicalKeycap: TerminalTouchKeycap {
    private typealias Art = MechanicalArtwork
    private let small: Bool
    private let drawer: Bool
    private let cap = UIView()
    private let shade = CALayer()
    private let glow = CALayer()
    /// A key in a drawer may scroll over the deck, so it brings its own opening along.
    private let floor = CALayer()
    private let subtitleLabel = UILabel()
    private let lockIndicator = UIView()
    private struct Prepared: Equatable {
        let size: CGSize
        let scale: CGFloat
        let theme: Art.Theme
        let highContrast: Bool
    }
    private var prepared: Prepared?
    private var materials: [Art.Material] = []
    private var images: [UIImage?] = []
    private var shape = Art.Shape(size: .zero, small: false, scale: 1)
    private var stroke = MechanicalStroke.resting(at: 0)

    override var palette: TerminalTouchKeyboardPalette? { didSet { updateColor() } }
    override var selected: Bool {
        didSet {
            guard selected != oldValue else { return }
            applyState()
            move()
        }
    }
    override var locked: Bool {
        didSet {
            guard locked != oldValue else { return }
            lockIndicator.isHidden = !locked
            setNeedsLayout()
        }
    }
    override var pressed: Bool { didSet { if pressed != oldValue { move() } } }

    private var tone: Art.Tone {
        if small { return .utility }
        if key.action == .key("\r"), !drawer { return .accent }
        return key.isText ? .letter : .utility
    }
    private var latches: Bool { switch key.action { case .modifier, .drawer, .nextLayout: true; default: false } }
    /// Where the key settles: a modifier that is on stays halfway down, like a latching switch.
    private var depth: Double { pressed ? 1 : (selected ? 0.5 : 0) }
    private var highContrast: Bool {
        UIAccessibility.isDarkerSystemColorsEnabled || traitCollection.accessibilityContrast == .high
    }
    private var motionAllowed: Bool {
        !UIAccessibility.isReduceMotionEnabled && !ProcessInfo.processInfo.isLowPowerModeEnabled && window != nil && !isHidden
    }

    /// The opening this cap stands in, in its superview's coordinates and on whole pixels.
    var opening: CGRect {
        let scale = max(1, traitCollection.displayScale)
        let origin = drawer ? superview?.frame.origin ?? .zero : .zero
        let inset = drawer ? CGSize(width: small ? 1 : 0, height: small ? 2 : 0) : (small ? CGSize(width: 2, height: 4.5) : CGSize(width: 2, height: 3.5))
        let rect = frame.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: inset.width, dy: inset.height)
        guard rect.width > 0, rect.height > 0 else { return CGRect(origin: frame.origin, size: .zero) }
        func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let left = snap(rect.minX), top = snap(rect.minY)
        return CGRect(x: left - origin.x, y: top - origin.y, width: snap(rect.maxX) - left, height: snap(rect.maxY) - top)
    }

    override var cornerInset: CGSize { CGSize(width: shape.gap + shape.side + 2.6, height: shape.gap + shape.back + 2.6) }
    override var legendBottomInset: CGFloat { shape.gap + shape.front + 1 }
    override var badgeInset: CGSize { CGSize(width: shape.gap + shape.side + 5, height: shape.gap + shape.front + 1) }

    init(_ key: TerminalTouchKeyboardModel.Key, small: Bool = false, drawer: Bool = false, subtitle: String? = nil) {
        self.small = small; self.drawer = drawer
        super.init(key, small: small)
        isAccessibilityElement = true
        accessibilityLabel = key.accessibility ?? key.title
        accessibilityTraits = [.keyboardKey]
        floor.isHidden = !drawer
        layer.addSublayer(floor)
        glow.opacity = 0
        layer.addSublayer(glow)
        cap.isUserInteractionEnabled = false
        cap.clipsToBounds = true
        addSubview(cap)
        shade.opacity = 0
        layer.addSublayer(shade)
        plate.isUserInteractionEnabled = false
        addSubview(plate)
        label.text = key.title
        label.textAlignment = .center
        label.baselineAdjustment = .alignCenters
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.65
        plate.addSubview(label)
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle == nil
        subtitleLabel.textAlignment = .center
        subtitleLabel.adjustsFontSizeToFitWidth = true
        subtitleLabel.minimumScaleFactor = 0.65
        subtitleLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        plate.addSubview(subtitleLabel)
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: small ? 16 : 19, weight: .medium)
        plate.addSubview(icon)
        lockIndicator.layer.cornerRadius = 1.25
        lockIndicator.isHidden = true
        plate.addSubview(lockIndicator)
        setSymbol(key.symbol)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self, UITraitAccessibilityContrast.self]) {
            (self: TerminalTouchMechanicalKeycap, _: UITraitCollection) in
            self.updateColor(); self.setNeedsLayout()
        }
        updateColor()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let scale = max(1, traitCollection.displayScale)
        let rect = opening.offsetBy(dx: -frame.minX, dy: -frame.minY), size = rect.size
        let visible = size.width > 6 && size.height > 6
        shape = Art.Shape(size: size, small: small, scale: scale)
        cap.frame = rect
        cap.layer.cornerRadius = Art.openingRadius
        shade.frame = rect
        floor.frame = rect
        floor.cornerRadius = cap.layer.cornerRadius
        glow.frame = rect.insetBy(dx: -Art.glowReach, dy: -Art.glowReach)
        plate.bounds = CGRect(origin: .zero, size: size)
        plate.center = CGPoint(x: rect.midX, y: rect.midY)
        cap.isHidden = !visible; plate.isHidden = !visible; glow.isHidden = !visible; shade.isHidden = !visible
        floor.isHidden = !visible || !drawer
        guard visible else { return }

        let preferred: CGFloat = small ? 13.5 : (drawer ? (subtitleLabel.isHidden ? 16 : 12) : (key.title.count == 1 ? 23 * legendScale : 15))
        let weight: UIFont.Weight = key.isText && !small && !drawer && key.title.count == 1 ? legendWeight(.regular) : .medium
        label.font = .systemFont(ofSize: min(preferred, max(10, size.height * 0.56)), weight: weight)
        let lift = -(shape.lift * scale).rounded() / scale
        let margin = shape.gap + shape.side + 1, bottom: CGFloat = locked ? 4 : 0
        label.frame = CGRect(x: margin, y: lift, width: max(0, size.width - margin * 2), height: max(0, size.height - bottom))
        layoutCorner()
        if !subtitleLabel.isHidden {
            let height = min(14, size.height * 0.38)
            label.frame.size.height = max(0, size.height - height - 4)
            subtitleLabel.frame = CGRect(x: 5, y: label.frame.maxY + lift, width: max(0, size.width - 10), height: height)
        }
        let symbol = CGSize(width: min(23, max(0, size.width - margin * 2 - 2)), height: min(21, max(0, size.height - (locked ? 15 : 11))))
        icon.frame = CGRect(x: (size.width - symbol.width) / 2, y: (size.height - bottom - symbol.height) / 2 + lift,
                            width: symbol.width, height: symbol.height)
        lockIndicator.frame = CGRect(x: (size.width - 14) / 2, y: size.height - shape.gap - shape.front - 5, width: 14, height: 2.5)
        updateColor()
        settle()
    }

    override func updateColor() {
        let next = Prepared(size: cap.bounds.size, scale: max(1, traitCollection.displayScale),
                            theme: Art.Theme(palette: palette, traits: traitCollection), highContrast: highContrast)
        // A cap still without its picture asks for it again.
        let waiting = !next.highContrast && next.size.width > 6 && images.contains { $0 == nil }
        guard next != prepared || waiting else { applyState(); return }
        prepared = next
        materials = (latches ? [false, true] : [false]).map {
            Art.Material(next.theme, tone: tone, lit: $0, highContrast: next.highContrast)
        }
        images = next.highContrast ? [] : materials.map {
            Art.cap(opening: next.size, scale: next.scale, material: $0, shape: shape, crowned: key.action == .text(" "), homing: key.isHomeKey)
        }
        let drawn = !next.highContrast && next.size.width > 6
        CATransaction.begin(); CATransaction.setDisableActions(true)
        floor.backgroundColor = drawn ? next.theme.floor.ui.cgColor : nil
        shade.contents = drawn ? Art.shade(opening: next.size, scale: next.scale, dark: next.theme.dark)?.cgImage : nil
        glow.contents = drawn ? Art.glow(opening: next.size, scale: next.scale, lamp: next.theme.lamp)?.cgImage : nil
        CATransaction.commit()
        applyState()
    }

    private func applyState() {
        let index = latches && selected ? 1 : 0
        guard materials.indices.contains(index) else { return }
        let material = materials[index], image = images.indices.contains(index) ? images[index] : nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        cap.layer.contents = image?.cgImage
        cap.layer.contentsScale = image?.scale ?? 1
        cap.backgroundColor = image == nil ? material.face.ui : .clear
        cap.layer.borderWidth = material.highContrast ? 1.5 : 0
        cap.layer.borderColor = material.ink.ui.cgColor
        let ink = legendInk(material.ink.ui, selected: index == 1, on: material.face.ui)
        label.textColor = ink; subtitleLabel.textColor = ink
        icon.tintColor = ink; lockIndicator.backgroundColor = ink
        CATransaction.commit()
        accessibilityTraits = selected ? [.keyboardKey, .selected] : [.keyboardKey]
    }

    // MARK: - Travel

    private static let strokeKey = "mechanical.stroke", glowKey = "mechanical.glow"
    private var lampLevel: Float {
        guard let theme = prepared?.theme, !highContrast, pressed || (latches && selected) else { return 0 }
        return theme.dark ? 0.85 : 0.6
    }

    private func move() {
        guard motionAllowed, !plate.isHidden else { finishVisualTransition(); return }
        let level = glow.presentation()?.opacity ?? glow.opacity
        stroke = stroke.moving(to: depth, at: CACurrentMediaTime())
        settle()
        // One clock drives the cap, its legend and the shadow over it, so they never part.
        let samples = stroke.samples()
        func play(_ path: String, on layer: CALayer, _ values: [Any]) {
            let animation = CAKeyframeAnimation(keyPath: path)
            animation.values = values
            animation.duration = stroke.duration
            layer.add(animation, forKey: Self.strokeKey)
        }
        play("contentsRect", on: cap.layer, samples.map { NSValue(cgRect: window(at: $0)) })
        play("transform.translation.y", on: plate.layer, samples.map { shape.travel * $0 })
        play("opacity", on: shade, samples.map { $0 })
        guard glow.opacity != level else { return }
        // The lamp comes on at once and goes out slowly, which is what shows once the finger is gone.
        let light = CABasicAnimation(keyPath: "opacity")
        light.fromValue = level
        light.duration = glow.opacity > level ? 0.04 : 0.34
        light.timingFunction = CAMediaTimingFunction(name: .easeOut)
        glow.add(light, forKey: Self.glowKey)
    }

    /// The part of the cap's picture in the opening: sliding it up sends the cap down.
    private func window(at depth: Double) -> CGRect {
        let height = max(1, cap.bounds.height)
        return CGRect(x: 0, y: -shape.travel * depth / height, width: 1, height: 1)
    }

    /// Model values for where the stroke ends; animations run on top of them.
    private func settle() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        cap.layer.contentsRect = window(at: stroke.to)
        plate.layer.transform = CATransform3DMakeTranslation(0, shape.travel * stroke.to, 0)
        shade.opacity = highContrast ? 0 : Float(stroke.to)
        glow.opacity = lampLevel
        CATransaction.commit()
    }

    override func finishVisualTransition() {
        for layer in [cap.layer, plate.layer, shade] { layer.removeAnimation(forKey: Self.strokeKey) }
        glow.removeAnimation(forKey: Self.glowKey)
        stroke = .resting(at: depth)
        settle()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { updateColor() }
        finishVisualTransition()
    }
}

final class TerminalTouchMechanicalKeyPreview: TerminalTouchKeyPreview {
    private typealias Art = MechanicalArtwork
    private var prepared: (size: CGSize, scale: CGFloat, material: Art.Material)?
    override var palette: TerminalTouchKeyboardPalette? { didSet { prepareArtwork() } }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 52, height: 55))
        isUserInteractionEnabled = false; isAccessibilityElement = false; accessibilityElementsHidden = true
        label.textAlignment = .center; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.6
        addSubview(label)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.shadowRadius = 7
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self, UITraitAccessibilityContrast.self]) {
            (self: TerminalTouchMechanicalKeyPreview, _: UITraitCollection) in self.prepareArtwork()
        }
        prepareArtwork()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 6, dy: 4).offsetBy(dx: 0, dy: -1)
        prepareArtwork()
    }
    private func prepareArtwork() {
        let theme = Art.Theme(palette: palette, traits: traitCollection)
        let highContrast = UIAccessibility.isDarkerSystemColorsEnabled || traitCollection.accessibilityContrast == .high
        let material = Art.Material(theme, tone: .letter, highContrast: highContrast)
        let scale = max(1, traitCollection.displayScale)
        if let prepared, prepared.material == material, prepared.size == bounds.size, prepared.scale == scale, layer.contents != nil { return }
        prepared = (bounds.size, scale, material)
        let image = highContrast ? nil : Art.cap(opening: bounds.size, scale: scale, material: material,
                                                 shape: Art.Shape(size: bounds.size, small: false, scale: scale))
        layer.contents = image?.cgImage
        layer.contentsScale = scale
        layer.cornerRadius = Art.openingRadius
        backgroundColor = image == nil ? material.face.ui : .clear
        layer.borderWidth = highContrast ? 1.5 : 0
        layer.borderColor = material.ink.ui.cgColor
        layer.shadowOpacity = theme.dark ? 0.5 : 0.24
        layer.shadowPath = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: Art.openingRadius).cgPath
        label.textColor = material.ink.ui
    }
}

final class TerminalTouchMechanicalDrawerButton: TerminalTouchDrawerButton {
    init(key: TerminalTouchKeyboardModel.Key, subtitle: String?, toolbar: Bool, palette: TerminalTouchKeyboardPalette?) {
        super.init(keycap: TerminalTouchMechanicalKeycap(key, small: toolbar, drawer: true, subtitle: subtitle))
        keycap.isUserInteractionEnabled = false; keycap.isAccessibilityElement = false; keycap.accessibilityElementsHidden = true
        keycap.palette = palette
        addSubview(keycap)
        accessibilityTraits.insert(.keyboardKey)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); keycap.frame = bounds }
    override var isSelected: Bool { didSet { keycap.selected = isSelected } }
    override func updateContactAppearance() { keycap.pressed = contactPressed }
    override func cancelInteraction() { super.cancelInteraction(); keycap.finishVisualTransition() }
}
#endif
