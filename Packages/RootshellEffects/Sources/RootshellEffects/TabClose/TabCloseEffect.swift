import Foundation

public nonisolated enum TabCloseEffect: String, CaseIterable, Sendable {
    case off
    case blackHole = "black-hole"
    case glass = "shattered-glass"
    case slime = "dripping-slime"
    case crt = "crt-power-off"

    public var title: String {
        switch self {
        case .off: String(localized: "Off", bundle: .module)
        case .blackHole: String(localized: "Black Hole", bundle: .module)
        case .glass: String(localized: "Shattered Glass", bundle: .module)
        case .slime: String(localized: "Dripping Slime", bundle: .module)
        case .crt: String(localized: "CRT Power-Off", bundle: .module)
        }
    }
}
