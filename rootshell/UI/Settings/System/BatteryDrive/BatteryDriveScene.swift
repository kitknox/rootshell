//
//  BatteryDriveScene.swift
//  rootshell
//
//  What BatteryDrive.metal needs to know about one frame: the theme's world,
//  the cars on the road, and where the overtaking truck is. No views here, so
//  a frame can be rendered without the app.
//

import SwiftUI

// MARK: - Cars

/// In the order BatteryDriveCar.h numbers them.
nonisolated enum BatteryDriveCar: Int, CaseIterable, Sendable {
    case sport, sedan, eco

    /// Road speed in metres per second.
    var speed: Double { [15, 7.5, 3.4][rawValue] }
    var tireRadius: Double { [0.355, 0.335, 0.29][rawValue] }
}

// MARK: - On the road

nonisolated extension ScenicLook {
    /// The room's companion comes along.
    enum Rider: Int { case none, headOut, lookingOut }
    var rider: Rider {
        switch room.companion {
        case .dog: .headOut
        case .cat, .fox, .owl: .lookingOut
        case .none, .fishbowl: .none
        }
    }

    var sun: PreviewRGB { world == .desert ? PreviewRGB(1, 0.86, 0.66) : rain ? PreviewRGB(0.62, 0.66, 0.72) : PreviewRGB(1, 0.97, 0.9) }

    /// The night's moon: how wide it looks and its color. A negative size is the ringed planet over the moon base.
    var moon: (size: Double, color: PreviewRGB) {
        switch world {
        case .castle: (0.075, palette.red.mix(PreviewRGB(1, 0.84, 0.58), 0.55))
        case .moon: (-0.052, palette.magenta.mix(.white, 0.3))
        default: (rain ? 0 : 0.032, PreviewRGB(0.98, 0.97, 0.92))
        }
    }

    var asphalt: PreviewRGB { isDay ? PreviewRGB(0.44, 0.45, 0.48) : PreviewRGB(0.27, 0.27, 0.32).mix(palette.background, 0.25) }

    /// Body paint: the theme's color, deepened the way lacquer deepens it.
    func paint(_ car: BatteryDriveCar) -> PreviewRGB {
        let base = [palette.red, palette.blue, palette.green][car.rawValue]
        let gray = base.luminance
        func deep(_ c: Double) -> Double { min(1, max(0, gray + (c - gray) * 1.35)) * 0.92 }
        return PreviewRGB(deep(base.r), deep(base.g), deep(base.b))
    }
}

// MARK: - Frame

/// Everything that moves, at one instant.
nonisolated struct BatteryDriveFrame: Sendable {
    var time = 0.0
    /// Metres covered since the page opened.
    var distance = 0.0
    var speed = 0.0
    /// How long each frame's shutter stays open.
    var exposure = 1.0 / 120
    var car = BatteryDriveCar.sport
    var plugged = 1.0
    /// The other car on the road, if there is one.
    var partner: Partner?
    /// How far along the overtaking truck is, or nil with none in sight.
    var truck: Double?
    var isStill = false
    /// The camera draws back and moves ahead to take in a second car: 1 and 0 with just the one.
    var zoom = 1.0
    var shift = 0.0
    /// Extra headlight, for a moment.
    var flash = 0.0

    struct Partner: Sendable {
        var car: BatteryDriveCar
        var x: Double
        var z: Double
        /// Wears the light bar of a pace car.
        var paces = false
    }

    /// Every repeating thing beside the road fits a whole number of times into this.
    private static let lap = 480.0

    /// The array BatteryDrive.metal unpacks. The order must match its `unpack`.
    func uniforms(size: CGSize, look: ScenicLook) -> [Float] {
        let along = distance.truncatingRemainder(dividingBy: Self.lap)
        func turn(_ car: BatteryDriveCar) -> Double { (distance / car.tireRadius).truncatingRemainder(dividingBy: 2 * .pi) }
        let bob = isStill ? 0 : 0.0035 * sin(time * [23, 11, 7][car.rawValue]) + 0.002 * sin(time * 17.3)
        let other = partner ?? Partner(car: .eco, x: -100, z: 0)
        var values: [Double] = [
            size.width, size.height, time.truncatingRemainder(dividingBy: 600), along,
            speed, isStill ? 0 : speed * exposure, look.isDay ? 1 : 0, plugged,
            look.isDay && !look.rain ? 0.12 : (look.world == .moon || look.world == .desert ? 0.25 : 1), look.rain ? 1 : 0, look.snow ? 1 : 0, isStill ? 1 : 0,
            Double(car.rawValue), Double(other.car.rawValue), turn(car), turn(other.car),
            other.x, other.z, other.paces ? 1 : 0, bob,
            truck ?? -100, zoom, look.isBuiltUp ? 1 : 0, look.moon.size,
        ]
        for color in [look.sky.top, look.sky.low, look.haze, look.isDay ? look.sun : look.moon.color, look.paint(car), look.paint(other.car), look.accent, look.lamp,
                      look.asphalt, look.verge, look.palette.red.mix(PreviewRGB(1, 0.08, 0.06), 0.6), look.accent] {
            values += color.components
        }
        values += [Double(look.rider.rawValue), shift, flash]
        return values.map(Float.init)
    }
}
