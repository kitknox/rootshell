//
//  FireworksModel.swift
//  rootshell
//
//  Aerial shells around the Settings logo: what each kind bursts into and
//  where every star is at any moment. Motion is closed form (drag, gravity
//  and a light breeze), so any instant can be drawn without history.
//

import SwiftUI

/// Design space: the logo sits centered, with room on every side for the show.
nonisolated enum FireworksStage {
    static let iconSide = 144.0
    static let side = 400.0
    /// A light breeze, in points per second, that everything in the air drifts with.
    static let wind = 3.2

    /// The logo's outline, centered on the origin.
    static var icon: Path {
        Path(roundedRect: CGRect(x: -iconSide / 2, y: -iconSide / 2, width: iconSide, height: iconSide),
             cornerRadius: iconSide * 0.2237, style: .continuous)
    }
}

/// Star colors, from the metal salts that make them.
nonisolated enum FireworkColor: Int, CaseIterable, Sendable {
    case gold, silver, red, green, blue, violet, aqua, amber

    /// Burning, on a dark sheet.
    var lit: PreviewRGB {
        switch self {
        case .gold: PreviewRGB(1.0, 0.76, 0.36)
        case .silver: PreviewRGB(0.86, 0.91, 1.0)
        case .red: PreviewRGB(1.0, 0.2, 0.16)
        case .green: PreviewRGB(0.32, 1.0, 0.45)
        case .blue: PreviewRGB(0.32, 0.5, 1.0)
        case .violet: PreviewRGB(0.76, 0.42, 1.0)
        case .aqua: PreviewRGB(0.3, 0.92, 1.0)
        case .amber: PreviewRGB(1.0, 0.5, 0.16)
        }
    }

    /// The same star against a light sheet, where white-hot reads as nothing.
    var ink: PreviewRGB {
        switch self {
        case .gold: PreviewRGB(0.86, 0.55, 0.04)
        case .silver: PreviewRGB(0.34, 0.41, 0.54)
        case .red: PreviewRGB(0.88, 0.1, 0.12)
        case .green: PreviewRGB(0.08, 0.64, 0.3)
        case .blue: PreviewRGB(0.14, 0.36, 0.95)
        case .violet: PreviewRGB(0.55, 0.22, 0.9)
        case .aqua: PreviewRGB(0.02, 0.6, 0.78)
        case .amber: PreviewRGB(0.7, 0.42, 0.06)
        }
    }

    func rgb(onLight: Bool) -> PreviewRGB { onLight ? ink : lit }
}

nonisolated enum FireworkKind: Int, CaseIterable, Sendable {
    /// Plain colored stars, often changing color as they burn.
    case peony
    /// Stars that shed long gold spark tails.
    case chrysanthemum
    /// Slow gold stars that hang and droop.
    case willow
    /// A flat ring seen at an angle, with a core of another color.
    case ring
    /// A few comets that each split into four.
    case crossette
    /// Thick gold comets that arc over.
    case palm
    /// Silver stars that end in flickering strobes.
    case strobe
    /// A dense gold crown that hangs the longest; the finale.
    case kamuro

    var recipe: FireworkRecipe {
        switch self {
        case .peony:
            FireworkRecipe(stars: 76, drag: 2.8, gravity: 22, life: 1.6, lifeSpread: 0.22, trail: 0.16, trailSamples: 3,
                           trailWidth: 1.0, head: 1.1, droop: 0, colorChange: 0.58)
        case .chrysanthemum:
            FireworkRecipe(stars: 64, drag: 2.5, gravity: 22, life: 1.7, lifeSpread: 0.2, trail: 0.5, trailSamples: 8,
                           trailWidth: 0.75, head: 0.95, droop: 9, sparkTrail: true, glitter: true, trailGain: 1.2)
        case .willow:
            FireworkRecipe(stars: 58, drag: 3.0, gravity: 30, life: 3.3, lifeSpread: 0.3, trail: 2.6, trailSamples: 22,
                           trailWidth: 0.65, head: 0.85, droop: 7, sparkTrail: true, glitter: true, trailGain: 1.6)
        case .ring:
            FireworkRecipe(stars: 40, drag: 2.7, gravity: 16, life: 1.6, lifeSpread: 0.12, trail: 0.16, trailSamples: 3,
                           trailWidth: 1.0, head: 1.1, droop: 0, pistil: 18)
        case .crossette:
            FireworkRecipe(stars: 6, drag: 2.0, gravity: 22, life: 1.4, lifeSpread: 0.15, trail: 0.34, trailSamples: 6,
                           trailWidth: 0.95, head: 1.15, droop: 4, sparkTrail: true)
        case .palm:
            FireworkRecipe(stars: 9, drag: 1.7, gravity: 36, life: 2.0, lifeSpread: 0.12, trail: 0.95, trailSamples: 14,
                           trailWidth: 1.7, head: 1.5, droop: 6, sparkTrail: true, glitter: true, trailGain: 1.2)
        case .strobe:
            FireworkRecipe(stars: 64, drag: 2.8, gravity: 20, life: 2.2, lifeSpread: 0.3, trail: 0.1, trailSamples: 2,
                           trailWidth: 0.8, head: 0.95, droop: 0, strobeFrom: 0.42)
        case .kamuro:
            FireworkRecipe(stars: 80, drag: 3.0, gravity: 26, life: 3.8, lifeSpread: 0.28, trail: 2.9, trailSamples: 24,
                           trailWidth: 0.65, head: 0.9, droop: 7, sparkTrail: true, glitter: true, trailGain: 1.6)
        }
    }
}

nonisolated struct FireworkRecipe: Sendable {
    let stars: Int
    /// How quickly the air slows a star, per second.
    let drag: Double
    let gravity: Double
    /// Seconds a star burns, and how much that varies from star to star.
    let life: Double
    let lifeSpread: Double
    /// Seconds of path a star's tail shows, and how finely it is drawn.
    let trail: Double
    let trailSamples: Int
    let trailWidth: Double
    let head: Double
    /// How hard shed sparks fall behind their star.
    let droop: Double
    /// Tails of hot gold sparks instead of the star's own color.
    var sparkTrail = false
    /// Sparks along the tail that catch and wink.
    var glitter = false
    /// How much brighter its tail burns than the star's own light suggests.
    var trailGain = 1.0
    /// Fraction of its life at which a star turns to its second color.
    var colorChange: Double? = nil
    /// Fraction of its life after which a star strobes.
    var strobeFrom: Double? = nil
    /// Slower stars of the second color in the middle.
    var pistil = 0
}

/// One shell, from launch to the last spark.
nonisolated struct FireworkShell: Sendable {
    let kind: FireworkKind
    /// Show time the rocket leaves the ground.
    let launch: Double
    /// Seconds to climb to its burst.
    let rise: Double
    /// Where the rocket comes into view, and where it bursts.
    let origin: CGPoint
    let burst: CGPoint
    /// How far its stars would travel with no gravity.
    let radius: Double
    let primary: FireworkColor
    let secondary: FireworkColor
    let seed: Int

    var burstTime: Double { launch + rise }

    /// When the last tail has burned away.
    var end: Double {
        let recipe = kind.recipe
        let split = kind == .crossette ? Self.crossetteSplit : 0
        return burstTime + split + recipe.life * (1 + recipe.lifeSpread) + recipe.trail + 0.1
    }

    static let crossetteSplit = 0.5

    // MARK: Stars

    nonisolated struct Star {
        /// Where and how fast it starts, at `birth` seconds after the burst.
        let start: CGPoint
        let velocity: CGVector
        let birth: Double
        /// Seconds after the burst it burns out.
        let death: Double
        /// Toward the viewer is 1, away is -1.
        let depth: Double
        /// Seconds after the burst it turns to the second color, if it does.
        let change: Double
        let usesSecondary: Bool
        let seed: Int
    }

    func stars() -> [Star] {
        let recipe = kind.recipe
        var stars: [Star] = []
        stars.reserveCapacity(recipe.stars * (kind == .crossette ? 5 : 1) + recipe.pistil)
        let speed = radius * recipe.drag
        let rotation = Rotation(yaw: noise(1) * 2 * .pi, pitch: noise(2) * .pi, roll: noise(3) * 2 * .pi)

        func life(_ index: Int) -> Double {
            recipe.life * (1 + (noise(100 + index) - 0.5) * 2 * recipe.lifeSpread)
        }
        func add(_ direction: Vector3, speed: Double, index: Int, secondary: Bool = false) {
            let lasts = life(index)
            let change = recipe.colorChange.map { lasts * ($0 + (noise(300 + index) - 0.5) * 0.1) } ?? .infinity
            stars.append(Star(start: burst, velocity: CGVector(dx: direction.x * speed, dy: direction.y * speed),
                              birth: 0, death: lasts, depth: direction.z, change: change,
                              usesSecondary: secondary, seed: seed &* 977 &+ index))
        }

        switch kind {
        case .ring:
            // A circle in a plane tipped toward the viewer.
            let tilt = 0.55 + noise(4) * 0.7
            let spin = noise(5) * 2 * .pi
            for index in 0..<recipe.stars {
                let theta = 2 * .pi * Double(index) / Double(recipe.stars)
                let flat = Vector3(x: cos(theta), y: sin(theta) * cos(tilt), z: sin(theta) * sin(tilt))
                add(flat.spun(spin), speed: speed * (0.98 + noise(200 + index) * 0.04), index: index)
            }
            for index in 0..<recipe.pistil {
                let direction = rotation.apply(Self.sphere(index, of: recipe.pistil))
                add(direction, speed: speed * 0.38, index: 1000 + index, secondary: true)
            }

        case .palm:
            // Arms thrown up and out, none straight down.
            for index in 0..<recipe.stars {
                let around = 2 * .pi * (Double(index) + noise(200 + index) * 0.4) / Double(recipe.stars)
                let direction = Vector3(x: cos(around) * 0.92, y: sin(around) * 0.7 - 0.38, z: sin(around) * 0.3).normalized
                add(direction, speed: speed * (0.92 + noise(220 + index) * 0.16), index: index)
            }

        case .crossette:
            // Comets that each break into four at a right angle to their path.
            let split = Self.crossetteSplit
            for index in 0..<recipe.stars {
                let direction = rotation.apply(Self.sphere(index, of: recipe.stars))
                let velocity = CGVector(dx: direction.x * speed, dy: direction.y * speed)
                let motion = FireworkMotion(drag: recipe.drag, gravity: recipe.gravity)
                stars.append(Star(start: burst, velocity: velocity, birth: 0, death: split, depth: direction.z,
                                  change: .infinity, usesSecondary: false, seed: seed &* 977 &+ index))
                let at = motion.offset(velocity, split)
                let carry = motion.velocity(velocity, split)
                let heading = atan2(carry.dy, carry.dx) + .pi / 4
                for arm in 0..<4 {
                    let angle = heading + Double(arm) * .pi / 2
                    let push = speed * 0.6
                    let child = CGVector(dx: carry.dx * 0.3 + cos(angle) * push, dy: carry.dy * 0.3 + sin(angle) * push)
                    stars.append(Star(start: CGPoint(x: burst.x + at.dx, y: burst.y + at.dy), velocity: child, birth: split,
                                      death: split + life(40 + index * 4 + arm) * 0.85, depth: direction.z,
                                      change: .infinity, usesSecondary: true, seed: seed &* 977 &+ 40 &+ index * 4 &+ arm))
                }
            }

        default:
            for index in 0..<recipe.stars {
                // A whisker of scatter so the sphere never looks machined.
                var direction = rotation.apply(Self.sphere(index, of: recipe.stars))
                direction = Vector3(x: direction.x + (noise(240 + index) - 0.5) * 0.05,
                                    y: direction.y + (noise(260 + index) - 0.5) * 0.05, z: direction.z).normalized
                add(direction, speed: speed * (0.95 + noise(200 + index) * 0.1), index: index)
            }
        }
        return stars
    }

    /// Point `index` of an even spread of `count` over the unit sphere.
    private static func sphere(_ index: Int, of count: Int) -> Vector3 {
        let y = 1 - 2 * (Double(index) + 0.5) / Double(count)
        let r = max(0, 1 - y * y).squareRoot()
        let phi = Double(index) * 2.399_963_229_7
        return Vector3(x: cos(phi) * r, y: y, z: sin(phi) * r)
    }

    func noise(_ salt: Int) -> Double { FireworksShow.noise(seed, salt) }

    var motion: FireworkMotion {
        let recipe = kind.recipe
        return FireworkMotion(drag: recipe.drag, gravity: recipe.gravity)
    }
}

/// Linear drag toward the breeze, plus gravity (y grows downward): closed form at any age.
nonisolated struct FireworkMotion {
    let drag: Double
    let gravity: Double
    var wind: Double { FireworksStage.wind }

    func offset(_ velocity: CGVector, _ age: Double) -> CGVector {
        let k = drag
        let reach = (1 - exp(-k * age)) / k
        let terminal = gravity / k
        return CGVector(dx: (velocity.dx - wind) * reach + wind * age,
                        dy: (velocity.dy - terminal) * reach + terminal * age)
    }

    func velocity(_ velocity: CGVector, _ age: Double) -> CGVector {
        let fade = exp(-drag * age)
        let terminal = gravity / drag
        return CGVector(dx: (velocity.dx - wind) * fade + wind, dy: (velocity.dy - terminal) * fade + terminal)
    }
}

nonisolated struct Vector3 {
    var x: Double, y: Double, z: Double

    var normalized: Vector3 {
        let length = max(0.0001, (x * x + y * y + z * z).squareRoot())
        return Vector3(x: x / length, y: y / length, z: z / length)
    }

    /// Turned about the viewing axis.
    func spun(_ angle: Double) -> Vector3 {
        Vector3(x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle), z: z)
    }
}

nonisolated struct Rotation {
    let yaw: Double, pitch: Double, roll: Double

    func apply(_ v: Vector3) -> Vector3 {
        // Roll about z, pitch about x, yaw about y.
        let a = v.spun(roll)
        let b = Vector3(x: a.x, y: a.y * cos(pitch) - a.z * sin(pitch), z: a.y * sin(pitch) + a.z * cos(pitch))
        return Vector3(x: b.x * cos(yaw) + b.z * sin(yaw), y: b.y, z: -b.x * sin(yaw) + b.z * cos(yaw))
    }
}
