#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit
import SwiftUI

struct TerminalTouchKeyboardPalette: Equatable {
    let background: UIColor
    let key: UIColor
    let pressedKey: UIColor
    let pressedInk: UIColor
    let ink: UIColor
    let toolbarInk: UIColor
    /// The theme's own accent, as drawn on its background.
    let accent: UIColor
    let isLight: Bool
    /// The key color was moved off the bed's to be seen on a light theme.
    let keysSeparated: Bool

    /// `separatesKeys` is for styles whose keys take the palette's key color as it is.
    init?(colors: ThemeManager.ThemeInfo.ThemeColors, separatesKeys: Bool) {
        guard let base = EffectiveSurface.resolve(backgroundHex: colors.background)?.terminal,
              let derived = ThemeUIColorDerivation.derive(from: colors) else { return nil }
        // A light theme's row color is within 3% of the bed, so keys vanish into it.
        keysSeparated = separatesKeys && base.isLight && PaletteManager.shared.improveTextContrast
        let key = keysSeparated
            ? ThemeContrast.ink(derived.sheetRowBackground, on: base, minimum: 1.3)
            : derived.sheetRowBackground
        let preferred = Color(hex: colors.foreground) ?? derived.tabText
        func rgb(_ color: Color) -> TerminalTouchKeyboardModel.RGB {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
            return .init(red: Double(r), green: Double(g), blue: Double(b))
        }
        func readable(on surface: Color) -> Color {
            if PaletteManager.shared.improveTextContrast {
                return ThemeContrast.ink(preferred, on: surface)
            }
            let ink = rgb(surface).readableInk(preferred: rgb(preferred))
            return Color(red: ink.red, green: ink.green, blue: ink.blue)
        }
        let ink = readable(on: key)
        let pressed = key.blended(toward: ink, amount: 0.1)
        self.background = UIColor(base)
        self.key = UIColor(key)
        self.pressedKey = UIColor(pressed)
        self.ink = UIColor(ink)
        self.pressedInk = UIColor(readable(on: pressed))
        self.toolbarInk = UIColor(readable(on: base))
        self.accent = UIColor(colors.vibrantAccentColor ?? ink)
        self.isLight = base.isLight
    }
}

enum TerminalTouchKeyboardAppearance {
    static let background = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 34 / 255, green: 34 / 255, blue: 39 / 255, alpha: 1)
            : UIColor(red: 210 / 255, green: 213 / 255, blue: 219 / 255, alpha: 1)
    }
    static let toolbar = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 38 / 255, green: 38 / 255, blue: 46 / 255, alpha: 1)
            : UIColor(red: 233 / 255, green: 235 / 255, blue: 240 / 255, alpha: 1)
    }
}

/// Apple draws capitals smaller and a weight heavier than lowercase, so
/// Shift doesn't swell letters to the key edges.
enum TerminalTouchLegend {
    static func isCapital(_ text: String?) -> Bool { text.map { $0.count == 1 && $0 != $0.lowercased() } ?? false }
    static func scale(_ text: String?) -> CGFloat { isCapital(text) ? 0.88 : 1 }
    static func weight(_ weight: UIFont.Weight, for text: String?) -> UIFont.Weight {
        guard isCapital(text) else { return weight }
        switch weight {
        case .regular: return .medium
        case .medium: return .semibold
        case .semibold: return .bold
        default: return weight
        }
    }
}

/// Rendering contract shared by keyboard styles. Input and hit testing stay in
/// TerminalTouchKeyboardView; each style owns its keycaps, previews, and drawers.
class TerminalTouchKeycap: UIView {
    let key: TerminalTouchKeyboardModel.Key
    let plate = UIView()
    let label = UILabel()
    let icon = UIImageView()
    var palette: TerminalTouchKeyboardPalette?
    var locked = false
    var activate: (() -> Void)?
    var pressed = false
    var selected = false
    private let glyphTint: UIColor?

    init(_ key: TerminalTouchKeyboardModel.Key, small: Bool = false) {
        self.key = key
        glyphTint = key.glyphColor.flatMap { UIColor(hex: $0) }
        super.init(frame: .zero)
    }

    /// The legend color for a style's `ink`. A chosen toolbar glyph color
    /// replaces it, except on a cap the style draws as selected.
    func legendInk(_ ink: UIColor, selected: Bool, on surface: @autoclosure () -> UIColor?) -> UIColor {
        guard !selected, let glyphTint else { return ink }
        return KeyboardToolbarManager.glyphInk(glyphTint, on: surface(), traits: traitCollection)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    var legendScale: CGFloat { TerminalTouchLegend.scale(label.text) }
    func legendWeight(_ weight: UIFont.Weight) -> UIFont.Weight { TerminalTouchLegend.weight(weight, for: label.text) }
    func setLegend(_ text: String) {
        guard label.text != text else { return }
        label.text = text
        setNeedsLayout()
    }
    func setSymbol(_ name: String?) {
        icon.image = name.flatMap { UIImage(systemName: $0) }
        label.isHidden = icon.image != nil
    }

    private var badge: UILabel?
    /// The badge's distance from the plate's right and bottom edges.
    var badgeInset: CGSize { CGSize(width: 8, height: 3) }

    /// A small muted tag pinned to the plate's bottom-right corner, like the
    /// language code on Space. Callers refresh it after `updateColor()`.
    func setBadge(_ text: String?) {
        guard let text else {
            badge?.removeFromSuperview()
            badge = nil
            return
        }
        let badge = self.badge ?? {
            let badge = UILabel()
            badge.font = .systemFont(ofSize: 11, weight: .medium, width: .condensed)
            badge.isAccessibilityElement = false
            badge.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
            plate.addSubview(badge)
            self.badge = badge
            return badge
        }()
        badge.text = text
        badge.textColor = label.textColor.withAlphaComponent(0.45)
        badge.sizeToFit()
        // Flexible left/top margins keep it in the corner as the plate resizes.
        badge.frame.origin = CGPoint(x: plate.bounds.width - badge.frame.width - badgeInset.width,
                                     y: plate.bounds.height - badge.frame.height - badgeInset.height)
    }

    private var corner: UILabel?
    private var cornerContent: (text: String?, symbol: String?)
    /// The space from the plate's right and top edges to the corner label's ink.
    var cornerInset: CGSize { CGSize(width: 4, height: max(3, plate.bounds.height * 0.1)) }
    /// The space the letter's descender keeps from the plate's bottom edge.
    var legendBottomInset: CGFloat { 2.5 }
    /// Above the letter instead of in the corner, for caps with no corners.
    var centersCorner: Bool { false }
    /// A wide cap has room for both side by side.
    private var stacksCorner: Bool { isCharacter && (centersCorner || plate.bounds.width < 56) }
    private var isCharacter: Bool { key.isText && key.title.count == 1 }
    /// Shorter caps cannot stack two characters anyone could read.
    private var showsCorner: Bool { corner != nil && plate.bounds.height >= (stacksCorner ? 30 : 20) }

    /// What a flick types, small in the plate's top-right corner: text, or a
    /// symbol's name. Callers refresh it after `updateColor()`.
    func setCorner(_ text: String?, symbol: String?) {
        guard text != nil || symbol != nil else {
            guard corner != nil else { return }
            corner?.removeFromSuperview()
            corner = nil
            cornerContent = (nil, nil)
            setNeedsLayout()
            return
        }
        let corner = self.corner ?? {
            let corner = UILabel()
            corner.isAccessibilityElement = false
            plate.addSubview(corner)
            self.corner = corner
            setNeedsLayout()
            return corner
        }()
        if cornerContent != (text, symbol) {
            cornerContent = (text, symbol)
            corner.font = cornerFont(for: text)
            corner.showKey(text ?? "", symbol: symbol, pointSize: 8.5, weight: .semibold)
            setNeedsLayout()
        }
        // Quieter than the letter, and still readable where contrast is asked for.
        let contrast = PaletteManager.shared.improveTextContrast || UIAccessibility.isDarkerSystemColorsEnabled
        corner.textColor = label.textColor.withAlphaComponent(contrast ? 0.85 : 0.6)
    }

    private var cornerSize: CGFloat { plate.bounds.height < 36 ? 9 : 11 }
    private func cornerFont(for text: String?) -> UIFont {
        // Marks this small vanish at the size that suits a digit.
        let isMark = text.map { $0.count == 1 && ".,`':;".contains($0) } ?? false
        return .systemFont(ofSize: cornerSize + (isMark ? 2 : 0), weight: isMark ? .bold : .medium)
    }

    /// Places the corner label, and fits the letter into what is left below it.
    /// Styles call this once the plate and the letter have their usual layout.
    func layoutCorner() {
        guard let corner else { return }
        corner.isHidden = !showsCorner
        guard showsCorner else { return }
        let size = plate.bounds.size, inset = cornerInset
        if cornerContent.symbol == nil { corner.font = cornerFont(for: cornerContent.text) }
        corner.sizeToFit()
        // Every label shares one band as tall as a digit, so a comma stays low in it and a quote high.
        let band = UIFont.systemFont(ofSize: cornerSize, weight: .medium).capHeight
        let baseline = inset.height + band
        corner.frame.origin = CGPoint(
            x: centersCorner && isCharacter ? (size.width - corner.frame.width) / 2 : size.width - corner.frame.width - inset.width,
            y: cornerContent.symbol == nil ? baseline - corner.font.ascender
                : inset.height + (band - corner.frame.height) / 2)
        guard stacksCorner else { return }
        let top = baseline + 2, room = size.height - legendBottomInset - top
        // Descenders reach about a fifth of the size below the baseline.
        let descent: CGFloat = 0.21
        let need = label.font.capHeight + label.font.pointSize * descent
        if need > room {
            label.font = label.font.withSize((label.font.pointSize * max(0, room) / need * 2).rounded(.down) / 2)
        }
        let font = label.font!
        let slack = max(0, room - font.capHeight - font.pointSize * descent)
        let letterBaseline = top + slack / 2 + font.capHeight
        // The label centers its line; the ink sits where the baseline puts it.
        label.frame.origin.y = letterBaseline - font.ascender + font.lineHeight / 2 - label.frame.height / 2
    }

    /// What a flick or a hold offers, for VoiceOver. Read when it asks: Shift changes
    /// it, and the keyboard switch and globe keys set actions of their own.
    var typingActions: (() -> [UIAccessibilityCustomAction])?
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard let actions = typingActions?(), !actions.isEmpty else { return super.accessibilityCustomActions }
            return actions + (super.accessibilityCustomActions ?? [])
        }
        set { super.accessibilityCustomActions = newValue }
    }

    func updateColor() {}
    func finishVisualTransition() {}
    override func accessibilityActivate() -> Bool { activate?(); return true }
}

class TerminalTouchKeyPreview: UIView {
    let label = UILabel()
    var palette: TerminalTouchKeyboardPalette?
    /// The lowercase legend at the phone size; capitals derive from it as keycaps do.
    var legend: (size: CGFloat, weight: UIFont.Weight) = (32, .regular)
    func legendFont(size: CGFloat, weight: UIFont.Weight) -> UIFont { .systemFont(ofSize: size, weight: weight) }
    var text: String? {
        get { label.text }
        set {
            label.text = newValue
            let grown = bounds.height / TerminalTouchKeyboardModel.phonePreviewSize.height
            label.font = legendFont(size: legend.size * grown * TerminalTouchLegend.scale(newValue),
                                    weight: TerminalTouchLegend.weight(legend.weight, for: newValue))
        }
    }
    /// Shows a key that types something other than a letter: its symbol, or its title.
    func show(_ title: String, symbol: String?) {
        text = title
        label.showKey(title, symbol: symbol, pointSize: legend.size * 0.75)
    }
}

extension UILabel {
    /// A key's symbol in the label's color, or its title.
    func showKey(_ title: String, symbol: String?, pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular) {
        let image = symbol.flatMap {
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
        }
        if let image {
            attributedText = NSAttributedString(attachment: NSTextAttachment(image: image.withRenderingMode(.alwaysTemplate)))
        } else {
            text = title
        }
    }
}

class TerminalTouchDrawerButton: TerminalTouchRepeatingButton {
    let keycap: TerminalTouchKeycap

    init(keycap: TerminalTouchKeycap) {
        self.keycap = keycap
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    /// Styles may render the drawer through a button configuration instead of
    /// the keycap itself, so palette changes must reach the owning button.
    func updatePalette(_ palette: TerminalTouchKeyboardPalette?) {
        keycap.palette = palette
    }
    func refreshAppearance() {
        isSelected = keycap.selected
        accessibilityTraits = keycap.accessibilityTraits.union(.button)
        accessibilityLabel = keycap.accessibilityLabel
        accessibilityValue = keycap.accessibilityValue
    }
}

extension TerminalTouchKeyboardModel.Style {
    @MainActor
    func makeKeycap(_ key: TerminalTouchKeyboardModel.Key, small: Bool = false) -> TerminalTouchKeycap {
        switch self {
        case .flat: TerminalTouchFlatKeycap(key, small: small)
        case .sculpted: TerminalTouchSculptedKeycap(key, small: small)
        case .mechanical: TerminalTouchMechanicalKeycap(key, small: small)
        case .steampunk: TerminalTouchSteampunkKeycap(key, small: small)
        case .phosphor, .beigeBox, .neonGrid, .circuitBoard:
            TerminalTouchRetroKeycap(key, design: retroDesign ?? .phosphor, small: small)
        }
    }

    @MainActor
    func makePreview() -> TerminalTouchKeyPreview {
        switch self {
        case .flat: TerminalTouchFlatKeyPreview()
        case .sculpted: TerminalTouchSculptedKeyPreview()
        case .mechanical: TerminalTouchMechanicalKeyPreview()
        case .steampunk: TerminalTouchSteampunkKeyPreview()
        case .phosphor, .beigeBox, .neonGrid, .circuitBoard:
            TerminalTouchRetroKeyPreview(design: retroDesign ?? .phosphor)
        }
    }

    @MainActor
    func makeDrawerButton(key: TerminalTouchKeyboardModel.Key, subtitle: String?, toolbar: Bool,
                          palette: TerminalTouchKeyboardPalette?) -> TerminalTouchDrawerButton {
        switch self {
        case .flat: TerminalTouchFlatDrawerButton(key: key, subtitle: subtitle, toolbar: toolbar, palette: palette)
        case .sculpted: TerminalTouchSculptedDrawerButton(key: key, subtitle: subtitle, toolbar: toolbar, palette: palette)
        case .mechanical: TerminalTouchMechanicalDrawerButton(key: key, subtitle: subtitle, toolbar: toolbar, palette: palette)
        case .steampunk: TerminalTouchSteampunkDrawerButton(key: key, subtitle: subtitle, toolbar: toolbar, palette: palette)
        case .phosphor, .beigeBox, .neonGrid, .circuitBoard:
            TerminalTouchRetroDrawerButton(key: key, design: retroDesign ?? .phosphor, subtitle: subtitle,
                                           toolbar: toolbar, palette: palette)
        }
    }
}

#endif
