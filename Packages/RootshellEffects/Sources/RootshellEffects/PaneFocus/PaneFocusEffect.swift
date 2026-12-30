import Foundation

public nonisolated enum PaneFocusEffect: String, CaseIterable, Sendable {
    case off
    case rackFocus = "rack-focus"
    case autofocus
    case jelly
    case ripple
    case foil
    case pixieDust = "pixie-dust"
    case smoke
    case foggedGlass = "fogged-glass"
    case embers
    case degauss
    case doze

    public var title: String {
        switch self {
        case .off: String(localized: "Off", bundle: .module)
        case .rackFocus: String(localized: "Rack Focus", bundle: .module)
        case .autofocus: String(localized: "Autofocus", bundle: .module)
        case .jelly: String(localized: "Jelly", bundle: .module)
        case .ripple: String(localized: "Ripple", bundle: .module)
        case .foil: String(localized: "Foil", bundle: .module)
        case .pixieDust: String(localized: "Pixie Dust", bundle: .module)
        case .smoke: String(localized: "Smoke", bundle: .module)
        case .foggedGlass: String(localized: "Fogged Glass", bundle: .module)
        case .embers: String(localized: "Embers", bundle: .module)
        case .degauss: String(localized: "Degauss", bundle: .module)
        case .doze: String(localized: "Doze", bundle: .module)
        }
    }

    public var summary: String {
        switch self {
        case .off: ""
        case .rackFocus: String(localized: "The pane pulls into focus like a camera lens.", bundle: .module)
        case .autofocus: String(localized: "Camera brackets hunt, then lock on.", bundle: .module)
        case .jelly: String(localized: "The pane gets a bump and wobbles.", bundle: .module)
        case .ripple: String(localized: "A ring of water spreads through the text.", bundle: .module)
        case .foil: String(localized: "Iridescent light sweeps over and catches the text.", bundle: .module)
        case .pixieDust: String(localized: "Sparkles race around the border.", bundle: .module)
        case .smoke: String(localized: "Smoke curls off one pane and is drawn into the other.", bundle: .module)
        case .foggedGlass: String(localized: "Condensation is wiped away as if by a sleeve.", bundle: .module)
        case .embers: String(localized: "The border catches fire while the old one cools to ash.", bundle: .module)
        case .degauss: String(localized: "A picture tube shudders and snaps clean.", bundle: .module)
        case .doze: String(localized: "One pane wakes with a hop and the other nods off.", bundle: .module)
        }
    }

    /// Redraws the terminal itself, so its text can bend and blur.
    var redrawsPicture: Bool {
        switch self {
        case .rackFocus, .jelly, .ripple, .foil, .foggedGlass, .degauss, .doze: true
        case .off, .autofocus, .pixieDust, .smoke, .embers: false
        }
    }

    /// Draws around and between the panes.
    var drawsLight: Bool {
        switch self {
        case .autofocus, .pixieDust, .smoke, .embers, .doze: true
        case .off, .rackFocus, .jelly, .ripple, .foil, .foggedGlass, .degauss: false
        }
    }

    /// Whether the light has anything to show for the sides that play: Doze's
    /// z's only rise from the pane that nods off.
    func drawsLight(losing: Bool, gaining: Bool) -> Bool {
        drawsLight && (losing || (gaining && self != .doze))
    }

    /// Text is back at rest by here, whatever the effect.
    static let pictureDuration: Float = 0.45

    /// Matches the timelines in PaneFocusLight.metal and PaneFocusSmoke.metal.
    var lightDuration: Float {
        switch self {
        case .autofocus: 0.5
        case .pixieDust: 1.1
        case .smoke, .embers: 1.05
        case .doze: 1.27
        case .off, .rackFocus, .jelly, .ripple, .foil, .foggedGlass, .degauss: Self.pictureDuration
        }
    }
}

/// Which side of a focus change animates.
public nonisolated enum PaneFocusMoment: String, CaseIterable, Sendable {
    case both
    case gaining
    case losing

    public var title: String {
        switch self {
        case .both: String(localized: "Both", bundle: .module)
        case .gaining: String(localized: "Gaining Focus", bundle: .module)
        case .losing: String(localized: "Losing Focus", bundle: .module)
        }
    }

    var playsGain: Bool { self != .losing }
    var playsLoss: Bool { self != .gaining }
}

public nonisolated enum PaneFocusStrength: String, CaseIterable, Sendable {
    case subtle
    case normal
    case bold

    public var title: String {
        switch self {
        case .subtle: String(localized: "Subtle", bundle: .module)
        case .normal: String(localized: "Normal", bundle: .module)
        case .bold: String(localized: "Bold", bundle: .module)
        }
    }

    var level: Float {
        switch self {
        case .subtle: 0.55
        case .normal: 1
        case .bold: 1.5
        }
    }
}
