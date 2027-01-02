#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit
import QuartzCore

extension TerminalTouchKeyboardModel.Style {
    var retroDesign: TerminalTouchRetroArtwork.Design? {
        switch self {
        case .phosphor: .phosphor
        case .beigeBox: .beigeBox
        case .neonGrid: .neonGrid
        case .circuitBoard: .circuitBoard
        case .flat, .sculpted, .mechanical, .steampunk: nil
        }
    }
}

@MainActor
private func retroLegendFont(_ design: TerminalTouchRetroArtwork.Design, size: CGFloat, weight: UIFont.Weight) -> UIFont {
    switch design {
    case .phosphor, .circuitBoard: return .monospacedSystemFont(ofSize: size, weight: weight)
    case .beigeBox:
        // Period caps were printed in a plain grotesque.
        return UIFont(name: weight.rawValue > UIFont.Weight.regular.rawValue ? "HelveticaNeue-Medium" : "HelveticaNeue", size: size)
            ?? .systemFont(ofSize: size, weight: weight)
    case .neonGrid:
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? font
    }
}

/// Phosphor and Neon legends glow; the rasterized shadow is redrawn only when text changes.
@MainActor
private func applyRetroGlow(_ views: [UIView], material: TerminalTouchRetroArtwork.Material, scale: CGFloat) {
    let glows = (material.design == .phosphor || material.design == .neonGrid) && !material.highContrast
        && material.face.luminance < 0.3
    for view in views {
        view.layer.shadowColor = material.accent.ui.cgColor
        view.layer.shadowOffset = .zero
        // Neon legends keep a crisp edge inside a wider, fainter halo.
        view.layer.shadowRadius = material.design == .phosphor ? 3 : 4.5
        view.layer.shadowOpacity = glows ? (material.design == .phosphor ? 0.9 : 0.85 * Float(material.brightness)) : 0
        view.layer.shouldRasterize = glows
        view.layer.rasterizationScale = scale
    }
}

final class TerminalTouchRetroKeycap: TerminalTouchKeycap {
    private typealias Art = TerminalTouchRetroArtwork
    weak var backdrop: TerminalTouchRetroBackdropView?
    private let design: Art.Design
    private let small: Bool
    private let drawer: Bool
    private let subtitleLabel = UILabel()
    private let artwork = UIImageView()
    private let homeMark = CAShapeLayer()
    private let lockIndicator = UIView()
    private struct Prepared: Equatable {
        let size: CGSize
        let scale: CGFloat
        let palette: TerminalTouchKeyboardPalette?
        let style: UIUserInterfaceStyle
        let contrast: Bool
        let solid: Bool
        let phosphor: TerminalTouchKeyboardModel.PhosphorColor
        let brightness: Double
        let lean: CGFloat
    }
    private var prepared: Prepared?
    private var materials: [Art.Material] = []
    private var images: [UIImage?] = []
    private var displayedIndex: Int?

    override var palette: TerminalTouchKeyboardPalette? { didSet { updateColor() } }
    override var selected: Bool {
        didSet {
            guard selected != oldValue else { return }
            let shown = artwork.layer.contents
            applyState()
            updateDim()
            if design == .beigeBox { animateContact(from: shown) }
        }
    }
    /// Beige Box draws a cap's sides as seen from the middle of the keyboard.
    var lean: CGFloat = 0 { didSet { if lean != oldValue { setNeedsLayout() } } }
    override var locked: Bool {
        didSet {
            guard locked != oldValue else { return }
            lockIndicator.isHidden = !locked
            setNeedsLayout()
        }
    }
    override var pressed: Bool {
        didSet {
            guard pressed != oldValue else { return }
            let shown = artwork.layer.contents
            applyState()
            animateContact(from: shown)
            if pressed { backdrop?.strike(from: self) } else { backdrop?.lift(self) }
        }
    }

    private var character: Bool { if case .text = key.action { return true }; return false }
    private var supportsSelection: Bool { switch key.action { case .modifier, .drawer, .nextLayout: return true; default: return false } }
    private var role: Art.Role { small ? .toolbar : (character && !drawer ? .letter : .utility) }
    /// Neon Grid bends Return from its one warm tube.
    private var tone: Art.Neon.Tone {
        if key.action == .key("\r"), !small, !drawer { return .primary }
        return !character || small ? .utility : .letter
    }
    /// This key as a light on Neon Grid's floor, in its superview's coordinates.
    var floorLight: TerminalTouchRetroArtwork.KeyLight {
        .init(rect: frame.insetBy(dx: drawer ? 1 : 3, dy: drawer ? 1 : 5), tone: tone)
    }
    private var motionAllowed: Bool { !UIAccessibility.isReduceMotionEnabled && !ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// Lamp light falls off toward the near right corner; the dark well shows through a dimmer cap.
    var dim: CGFloat = 0 { didSet { updateDim() } }
    private func updateDim() { artwork.alpha = selected ? 1 : 1 - dim }
    /// The cap's outline inside its cell. Beige Box's skirts nearly touch, as real caps do.
    private var capInset: CGSize {
        if design == .beigeBox { return drawer && !small ? .zero : CGSize(width: 1.25, height: small && !drawer ? 4 : 2) }
        return drawer ? CGSize(width: 1, height: 1) : CGSize(width: 3, height: 5)
    }
    /// The cap's outline in its superview's coordinates.
    var footprint: CGRect { frame.insetBy(dx: capInset.width, dy: capInset.height) }
    /// How far down the cap rests. A held modifier on Beige Box latches partway, like a locking switch.
    private var sink: CGFloat {
        if pressed { return 1 }
        return design == .beigeBox && selected ? (small ? 1 : 0.5) : 0
    }
    private var travel: CGFloat {
        if design == .beigeBox { return Art.BeigeShape(size: plate.bounds.size, role: role).travel * sink }
        let scale = max(1, traitCollection.displayScale)
        return pressed ? ((small ? 0.6 : 1.1) * scale).rounded() / scale : 0
    }

    override var badgeInset: CGSize {
        guard design == .beigeBox else { return super.badgeInset }
        let shape = Art.BeigeShape(size: plate.bounds.size, role: role)
        return CGSize(width: shape.side + 5, height: shape.front + 1)
    }

    override var cornerInset: CGSize {
        guard design == .beigeBox else { return super.cornerInset }
        // On the cap's face, inside its skirt.
        let shape = Art.BeigeShape(size: plate.bounds.size, role: role)
        return CGSize(width: shape.side + 2.5 - lean, height: shape.back + 2.5)
    }
    override var legendBottomInset: CGFloat {
        guard design == .beigeBox else { return super.legendBottomInset }
        return Art.BeigeShape(size: plate.bounds.size, role: role).front + 0.5
    }

    init(_ key: TerminalTouchKeyboardModel.Key, design: TerminalTouchRetroArtwork.Design, small: Bool = false,
         drawer: Bool = false, subtitle: String? = nil) {
        self.design = design; self.small = small; self.drawer = drawer
        super.init(key, small: small)
        isAccessibilityElement = true
        accessibilityLabel = key.accessibility ?? key.title
        accessibilityTraits = [.keyboardKey]
        plate.isUserInteractionEnabled = false
        addSubview(plate)
        artwork.isUserInteractionEnabled = false
        plate.addSubview(artwork)
        homeMark.fillColor = UIColor.clear.cgColor
        homeMark.lineCap = .round; homeMark.lineWidth = 1
        plate.layer.addSublayer(homeMark)
        label.text = key.title
        label.textAlignment = .center
        label.baselineAdjustment = .alignCenters
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = small ? 0.5 : 0.65
        plate.addSubview(label)
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle == nil
        subtitleLabel.textAlignment = .center
        subtitleLabel.adjustsFontSizeToFitWidth = true
        subtitleLabel.minimumScaleFactor = 0.65
        subtitleLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        plate.addSubview(subtitleLabel)
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: small ? 16 : 20, weight: .medium)
        plate.addSubview(icon)
        lockIndicator.layer.cornerRadius = 1.25
        lockIndicator.isHidden = true
        plate.addSubview(lockIndicator)
        setSymbol(key.symbol)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self, UITraitAccessibilityContrast.self]) {
            (self: TerminalTouchRetroKeycap, _: UITraitCollection) in
            self.updateColor(); self.finishVisualTransition(); self.setNeedsLayout()
        }
        updateColor()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let scale = max(1, traitCollection.displayScale)
        let rect = bounds.insetBy(dx: capInset.width, dy: capInset.height)
        let size = CGSize(width: max(0, floor(rect.width * scale) / scale), height: max(0, floor(rect.height * scale) / scale))
        plate.bounds = CGRect(origin: .zero, size: size)
        plate.center = CGPoint(x: bounds.midX, y: bounds.midY)
        plate.isHidden = size.width <= 6 || size.height <= 6
        let preferred: CGFloat = small ? 13 : (drawer ? (subtitleLabel.isHidden ? 16 : 12) : (key.title.count == 1 ? 23 * legendScale : 15))
        let weight: UIFont.Weight = character && !small && !drawer ? legendWeight(.regular) : .medium
        label.font = retroLegendFont(design, size: min(preferred, max(10, size.height * 0.6)), weight: weight)
        let lift = (Art.legendOffset(size: size, role: role, design: design) * scale).rounded() / scale
        let bottom: CGFloat = locked ? 4 : 0
        let shape = design == .beigeBox ? Art.BeigeShape(size: size, role: role) : nil
        let tight = small && !drawer
        let margin = shape.map { $0.side + (tight ? 0 : 1.5) } ?? (tight ? 2 : 4)
        label.frame = CGRect(x: margin + lean, y: lift, width: max(0, size.width - margin * 2), height: max(0, size.height - bottom))
        layoutCorner()
        if !subtitleLabel.isHidden {
            let subtitleHeight = min(14, size.height * 0.38)
            label.frame.size.height = max(0, size.height - subtitleHeight - 4)
            subtitleLabel.frame = CGRect(x: 5 + lean, y: label.frame.maxY + lift, width: max(0, size.width - 10), height: subtitleHeight)
        }
        let iconSize = CGSize(width: min(23, max(0, size.width - 9)), height: min(22, max(0, size.height - (locked ? 11 : 8))))
        icon.frame = CGRect(x: (size.width - iconSize.width) / 2 + lean, y: (size.height - bottom - iconSize.height) / 2 + lift,
                            width: iconSize.width, height: iconSize.height)
        lockIndicator.frame = CGRect(x: (size.width - 14) / 2 + lean, y: size.height - 4.5 - (shape?.front ?? -lift), width: 14, height: 2.5)
        let mark = UIBezierPath()
        // Beige Box moulds the ridge into the cap.
        if key.isHomeKey, design != .beigeBox || materials.first?.highContrast != false {
            mark.move(to: CGPoint(x: size.width / 2 - 2.5, y: size.height - 5 + lift))
            mark.addLine(to: CGPoint(x: size.width / 2 + 2.5, y: size.height - 5 + lift))
        }
        homeMark.path = mark.cgPath
        updateColor()
        CATransaction.commit()
    }

    override func updateColor() {
        let phosphor = SettingsStore.shared.value(Settings.Keyboard.touchPhosphorColor)
        let next = Prepared(size: plate.bounds.size, scale: max(1, traitCollection.displayScale), palette: palette,
                            style: traitCollection.userInterfaceStyle,
                            contrast: UIAccessibility.isDarkerSystemColorsEnabled || traitCollection.accessibilityContrast == .high,
                            solid: UIAccessibility.isReduceTransparencyEnabled, phosphor: phosphor,
                            brightness: design == .neonGrid ? Art.Neon.brightness : 1, lean: lean)
        // A Beige Box cap still without its image asks for it again.
        let waiting = design == .beigeBox && next.size.width > 6 && images.contains { $0 == nil }
        guard next != prepared || waiting else { applyState(); return }
        prepared = next
        let selections = supportsSelection ? [false, true] : [false]
        materials = selections.flatMap { selected in
            [false, true].map { pressed in
                Art.Material(design: design, palette: palette, traits: traitCollection, phosphor: phosphor,
                             utility: !character || small, primary: tone == .primary, selected: selected, pressed: pressed)
            }
        }
        images = materials.enumerated().map { index, material in
            let pose = Art.BeigePose(domed: key.action == .text(" "), homing: key.isHomeKey, lean: lean,
                                     sink: index % 2 == 1 ? 1 : (material.selected ? (small ? 1 : 0.5) : 0))
            return Art.cap(size: next.size, scale: next.scale, material: material, role: role, pressed: index % 2 == 1, pose: pose)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        artwork.frame = plate.bounds.insetBy(dx: -Art.padding, dy: -Art.padding)
        CATransaction.commit()
        displayedIndex = nil
        applyState()
    }

    private func applyState() {
        let index = (supportsSelection && selected ? 2 : 0) + (pressed ? 1 : 0)
        guard materials.indices.contains(index), displayedIndex != index else { return }
        // A neon tube doesn't go dark at once: a released key's light decays.
        let afterglow = design == .neonGrid && displayedIndex == index + 1 && index % 2 == 0
            && motionAllowed && window != nil && !isHidden
        displayedIndex = index
        let material = materials[index]
        CATransaction.begin(); CATransaction.setDisableActions(true)
        artwork.image = images.indices.contains(index) ? images[index] : nil
        if afterglow {
            let fade = CATransition()
            fade.type = .fade; fade.duration = 0.24
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            artwork.layer.add(fade, forKey: "retro.afterglow")
        } else {
            artwork.layer.removeAnimation(forKey: "retro.afterglow")
        }
        plate.backgroundColor = artwork.image == nil ? material.face.ui : .clear
        let ink = legendInk(material.ink.ui, selected: index >= 2, on: material.face.ui)
        label.textColor = ink; subtitleLabel.textColor = ink
        icon.tintColor = ink; lockIndicator.backgroundColor = ink
        // Neon Grid's home marks are short lengths of the key's own tube.
        let tubeMark = design == .neonGrid && !material.highContrast && !material.selected
        homeMark.strokeColor = tubeMark ? material.accent.mix(material.dark ? .white : material.detail, 0.3).ui.cgColor
            : ink.withAlphaComponent(material.highContrast ? 1 : 0.5).cgColor
        homeMark.lineWidth = tubeMark ? 1.3 : 1
        homeMark.shadowColor = material.accent.ui.cgColor
        homeMark.shadowOffset = .zero
        homeMark.shadowRadius = 2
        homeMark.shadowOpacity = tubeMark && material.dark ? 0.9 * Float(material.brightness) : 0
        applyRetroGlow([label, icon], material: material, scale: max(1, traitCollection.displayScale))
        CATransaction.commit()
        accessibilityTraits = selected ? [.keyboardKey, .selected] : [.keyboardKey]
    }

    private func animateContact(from shown: Any?) {
        let previous = plate.layer.presentation()?.transform.m42 ?? plate.layer.transform.m42
        finishVisualTransition()
        guard motionAllowed, window != nil, !isHidden, !plate.isHidden else { return }
        let animation: CABasicAnimation
        if pressed {
            let down = CABasicAnimation(keyPath: "transform.translation.y")
            down.duration = design == .beigeBox ? 0.06 : 0.045
            down.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animation = down
        } else {
            let spring = CASpringAnimation(keyPath: "transform.translation.y")
            spring.mass = 0.6; spring.stiffness = design == .beigeBox ? 520 : 680; spring.damping = 34
            spring.duration = min(0.28, spring.settlingDuration)
            animation = spring
        }
        animation.fromValue = previous; animation.toValue = travel
        plate.layer.add(animation, forKey: "retro.contactTravel")
        guard design == .beigeBox, let shown, let image = artwork.layer.contents else { return }
        // The pressed cap is drawn with its foot moved up by the travel, so it has to arrive with the travel.
        let sinking = CABasicAnimation(keyPath: "contents")
        sinking.fromValue = shown; sinking.toValue = image
        sinking.duration = pressed ? animation.duration : 0.1
        sinking.timingFunction = CAMediaTimingFunction(name: .easeOut)
        artwork.layer.add(sinking, forKey: "retro.contactArtwork")
    }
    override func finishVisualTransition() {
        plate.layer.removeAnimation(forKey: "retro.contactTravel")
        artwork.layer.removeAnimation(forKey: "retro.afterglow")
        artwork.layer.removeAnimation(forKey: "retro.contactArtwork")
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Beige Box paints the pressed cap's foot where it stood, so its face has to move even without the animation.
        plate.layer.transform = CATransform3DMakeTranslation(0, motionAllowed || design == .beigeBox ? travel : 0, 0)
        CATransaction.commit()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { updateColor() }
        finishVisualTransition()
    }
}

final class TerminalTouchRetroKeyPreview: TerminalTouchKeyPreview {
    private typealias Art = TerminalTouchRetroArtwork
    private let design: Art.Design
    private let artwork = UIImageView()
    private var prepared: (size: CGSize, scale: CGFloat, material: Art.Material)?
    override var palette: TerminalTouchKeyboardPalette? { didSet { prepareArtwork() } }

    init(design: TerminalTouchRetroArtwork.Design) {
        self.design = design
        super.init(frame: CGRect(x: 0, y: 0, width: 52, height: 55))
        isUserInteractionEnabled = false; isAccessibilityElement = false; accessibilityElementsHidden = true
        addSubview(artwork)
        legend = (30, .regular)
        label.textAlignment = .center; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.6
        addSubview(label)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self, UITraitAccessibilityContrast.self]) {
            (self: TerminalTouchRetroKeyPreview, _: UITraitCollection) in self.prepareArtwork()
        }
        prepareArtwork()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func legendFont(size: CGFloat, weight: UIFont.Weight) -> UIFont { retroLegendFont(design, size: size, weight: weight) }
    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 6, dy: 4).offsetBy(dx: 0, dy: Art.legendOffset(size: bounds.size, role: .preview, design: design))
        prepareArtwork()
    }
    private func prepareArtwork() {
        let material = Art.Material(design: design, palette: palette, traits: traitCollection,
                                    phosphor: SettingsStore.shared.value(Settings.Keyboard.touchPhosphorColor))
        let scale = max(1, traitCollection.displayScale)
        if let prepared, prepared.material == material, prepared.size == bounds.size, prepared.scale == scale, artwork.image != nil { return }
        prepared = (bounds.size, scale, material)
        artwork.frame = bounds.insetBy(dx: -Art.padding, dy: -Art.padding)
        artwork.image = Art.cap(size: bounds.size, scale: scale, material: material, role: .preview, pressed: false)
        label.textColor = material.ink.ui
        applyRetroGlow([label], material: material, scale: scale)
    }
}

final class TerminalTouchRetroDrawerButton: TerminalTouchDrawerButton {
    init(key: TerminalTouchKeyboardModel.Key, design: TerminalTouchRetroArtwork.Design, subtitle: String?, toolbar: Bool,
         palette: TerminalTouchKeyboardPalette?) {
        super.init(keycap: TerminalTouchRetroKeycap(key, design: design, small: toolbar, drawer: true, subtitle: subtitle))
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
