//
//  ScenicLook.swift
//  rootshell
//
//  Where a theme's room stands, and what the light is like there. The
//  landscapes in Settings all take their colors from here.
//

import SwiftUI

/// The places a theme's room can look out on.
nonisolated enum ScenicWorld: Equatable, Sendable {
    case countryside, city, tokyo, alps, forest, coast, desert, moon, castle

    init(_ room: ThemeRoom) {
        switch room.feature {
        case .tokyo, .tokyoStorm, .tokyoMoon: self = .tokyo
        case .vampire, .stainedGlass: self = .castle
        default:
            switch room.view {
            case .sky, .rain: self = room.style == .castle ? .castle : .countryside
            case .city: self = .city
            case .snow: self = .alps
            case .forest: self = .forest
            case .ocean: self = .coast
            case .desert: self = .desert
            case .space: self = .moon
            }
        }
    }
}

/// One theme's outdoors: its world, its weather, and the colors in it.
nonisolated struct ScenicLook: Equatable, Sendable {
    let palette: ThemeRoomPalette
    let accent: PreviewRGB
    let world: ScenicWorld
    let rain: Bool
    let room: ThemeRoom

    init(palette: ThemeRoomPalette, accent: PreviewRGB, room: ThemeRoom) {
        self.palette = palette
        self.accent = accent
        self.room = room
        world = ScenicWorld(room)
        rain = room.view == .rain || room.feature == .tokyoStorm
    }

    var isDay: Bool { palette.isLight && world != .moon }
    var snow: Bool { world == .alps }
    var isBuiltUp: Bool { world == .city || world == .tokyo }

    /// The same skies the room's window shows.
    var sky: (top: PreviewRGB, low: PreviewRGB) {
        let p = palette
        switch (world, isDay) {
        case (.desert, true): return (PreviewRGB(0.42, 0.62, 0.86), PreviewRGB(1, 0.84, 0.62))
        case (.desert, false): return (PreviewRGB(0.10, 0.08, 0.24), PreviewRGB(0.78, 0.38, 0.32))
        case (.alps, true): return (PreviewRGB(0.40, 0.63, 0.90), PreviewRGB(0.88, 0.94, 1))
        case (.moon, _): return (PreviewRGB(0.015, 0.015, 0.05).mix(p.blue, 0.03), PreviewRGB(0.10, 0.06, 0.20).mix(p.magenta, 0.10))
        case (.castle, false): return (PreviewRGB(0.10, 0.04, 0.20).mix(p.magenta, 0.06), PreviewRGB(0.62, 0.18, 0.42).mix(p.magenta, 0.25))
        case (.city, false), (.tokyo, false): return (PreviewRGB(0.03, 0.04, 0.13).mix(p.blue, 0.08), PreviewRGB(0.24, 0.17, 0.38).mix(p.magenta, 0.18))
        case (_, true) where rain: return (PreviewRGB(0.45, 0.51, 0.59), PreviewRGB(0.72, 0.77, 0.83))
        case (_, false) where rain: return (PreviewRGB(0.05, 0.065, 0.11), PreviewRGB(0.17, 0.19, 0.29).mix(p.magenta, 0.08))
        case (_, true): return (PreviewRGB(0.24, 0.53, 0.90).mix(p.blue, 0.2), PreviewRGB(0.80, 0.91, 1))
        case (_, false): return (PreviewRGB(0.03, 0.05, 0.14).mix(p.blue, 0.10), PreviewRGB(0.15, 0.19, 0.38).mix(p.blue, 0.15))
        }
    }

    /// Glow along the horizon.
    var haze: PreviewRGB {
        let p = palette
        if isDay { return PreviewRGB(1, 0.95, 0.86).mix(p.magenta, 0.06).mix(.black, 0.35) }
        switch world {
        case .city, .tokyo: return p.magenta.mix(PreviewRGB(1, 0.55, 0.3), 0.5).mix(.black, 0.45)
        case .castle: return p.magenta.mix(p.red, 0.4).mix(.black, 0.35)
        case .desert: return PreviewRGB(1, 0.5, 0.3).mix(.black, 0.4)
        default: return p.magenta.mix(p.blue, 0.5).mix(.black, 0.62)
        }
    }

    var verge: PreviewRGB {
        let p = palette
        switch world {
        case .countryside: return isDay ? PreviewRGB(0.38, 0.60, 0.30).mix(p.green, 0.2) : PreviewRGB(0.10, 0.17, 0.17)
        case .forest: return isDay ? PreviewRGB(0.25, 0.44, 0.25).mix(p.green, 0.15) : PreviewRGB(0.06, 0.13, 0.11)
        case .city, .tokyo: return isDay ? PreviewRGB(0.58, 0.60, 0.64) : PreviewRGB(0.13, 0.13, 0.20)
        case .alps: return isDay ? PreviewRGB(0.92, 0.95, 1) : PreviewRGB(0.34, 0.40, 0.58)
        case .coast: return isDay ? PreviewRGB(0.90, 0.82, 0.62) : PreviewRGB(0.25, 0.25, 0.33)
        case .desert: return isDay ? PreviewRGB(0.88, 0.62, 0.40) : PreviewRGB(0.32, 0.19, 0.22)
        case .moon: return PreviewRGB(0.42, 0.40, 0.48)
        case .castle: return PreviewRGB(0.13, 0.08, 0.16)
        }
    }

    var lamp: PreviewRGB { palette.yellow.mix(PreviewRGB(1, 0.84, 0.58), 0.5).mix(.white, 0.25) }
}
