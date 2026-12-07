//
//  FireworksShow.swift
//  rootshell
//
//  The running order: single shells trading sides, then a finale that
//  ends in a gold crown, then a breath of dark sky. Every cycle is drawn
//  fresh from its own seed, so the show never quite repeats. Stateless,
//  so a paused timeline costs nothing and resumes anywhere.
//

import CoreGraphics
import Foundation

nonisolated enum FireworksShow {
    static let cycle = 46.0
    /// Where the finale starts in each cycle.
    static let finale = 32.5

    /// Every shell in the air, or still trailing, at `time`.
    static func shells(at time: Double) -> [FireworkShell] {
        let current = Int((time / cycle).rounded(.down))
        // The previous cycle's crown is still hanging as this one opens.
        return (max(0, current - 1)...max(0, current)).flatMap { program(cycle: $0) }
            .filter { $0.launch <= time && time < $0.end }
    }

    /// Where bursts go around the logo, in design points. The Settings card clips the row,
    /// so every burst stays inside `reach` of the logo's middle.
    private enum Spot: Int, CaseIterable {
        case left, right, lowLeft, lowRight, highLeft, highRight, top

        var burst: CGPoint {
            switch self {
            case .left: CGPoint(x: -104, y: -50)
            case .right: CGPoint(x: 104, y: -50)
            case .lowLeft: CGPoint(x: -114, y: 4)
            case .lowRight: CGPoint(x: 114, y: 4)
            case .highLeft: CGPoint(x: -56, y: -110)
            case .highRight: CGPoint(x: 56, y: -110)
            case .top: CGPoint(x: 0, y: -116)
            }
        }

        /// Bursts low beside the logo and high above it stay smaller.
        var radius: Double {
            switch self {
            case .left, .right: 54
            case .lowLeft, .lowRight: 42
            case .highLeft, .highRight: 42
            case .top: 38
            }
        }

        /// Farthest a star may land to either side of the logo's middle, and above it.
        static let reach = 150.0
        static let ceiling = 156.0

        var isLeft: Bool { self == .left || self == .lowLeft || self == .highLeft }
        var isRight: Bool { self == .right || self == .lowRight || self == .highRight }
    }

    private static let colors: [FireworkColor] = [.gold, .gold, .gold, .silver, .silver, .red, .green, .blue, .violet, .aqua]
    private static let openers: [FireworkKind] = [.peony, .chrysanthemum, .willow, .ring, .crossette, .palm, .strobe, .peony, .chrysanthemum]

    /// One cycle's shells, in launch order.
    static func program(cycle index: Int) -> [FireworkShell] {
        let base = Double(index) * cycle
        let salt = index &* 7919
        var shells: [FireworkShell] = []
        var serial = 0

        func shell(_ kind: FireworkKind, at time: Double, spot: Spot, primary: FireworkColor? = nil) {
            serial += 1
            let seed = salt &+ serial
            func roll(_ n: Int) -> Double { noise(seed, n) }
            let burst = CGPoint(x: spot.burst.x + (roll(1) - 0.5) * 16, y: spot.burst.y + (roll(2) - 0.5) * 20)
            // Side shells climb past the title from below; high ones rise from behind the logo.
            let high = spot == .top || spot == .highLeft || spot == .highRight
            let origin = high
                ? CGPoint(x: burst.x * 0.75 + (roll(3) - 0.5) * 10, y: 30)
                : CGPoint(x: burst.x + (roll(3) - 0.5) * 18 - FireworksStage.wind * 1.2, y: 122)
            let rise = 0.78 + (origin.y - burst.y) * 0.0034 + roll(4) * 0.12
            var radius = spot.radius * (0.9 + roll(5) * 0.18)
            if kind == .palm || kind == .crossette { radius *= 1.08 }
            if kind == .willow || kind == .kamuro { radius *= 0.92 }
            // Gravity takes some of the climb out of upward stars, so the top has a little give.
            radius = min(radius, Spot.reach - abs(burst.x), (burst.y + Spot.ceiling) / 0.85)
            let first = primary ?? pick(kind, roll(6))
            var second = colors[Int(roll(7) * Double(colors.count)) % colors.count]
            if second == first { second = first == .gold ? .silver : .gold }
            shells.append(FireworkShell(kind: kind, launch: base + time, rise: rise, origin: origin, burst: burst, radius: radius,
                                        primary: first, secondary: second, seed: seed))
        }

        // The opening run: singles and the odd pair, each on a fresh spot.
        var order = openers
        for index in order.indices.reversed() {
            order.swapAt(index, Int(noise(salt, 50 + index) * Double(index + 1)) % (index + 1))
        }
        var time = 0.0
        var last: Spot = noise(salt, 60) < 0.5 ? .right : .left
        var step = 0
        while time < finale - 3 {
            let kind = order[step % order.count]
            let spot = nextSpot(after: last, roll: noise(salt, 70 + step))
            shell(kind, at: time, spot: spot)
            // Now and then a partner fires on the other side.
            if noise(salt, 90 + step) < 0.22, kind != .willow {
                let partner = mirror(spot)
                shell(kind == .crossette ? .peony : kind, at: time + 0.16, spot: partner)
            }
            last = spot
            time += [1.9, 2.3, 2.6, 3.0, 3.4][Int(noise(salt, 110 + step) * 5) % 5]
            if kind == .willow || kind == .palm { time += 0.6 }
            step += 1
        }

        // The finale: a quickening volley, then the crown.
        let volley: [Spot] = [.left, .right, .highLeft, .lowRight, .top, .lowLeft, .highRight, .right, .left, .top]
        let kinds: [FireworkKind] = [.peony, .peony, .strobe, .chrysanthemum, .ring, .peony, .strobe, .chrysanthemum, .peony, .crossette]
        var at = finale
        for index in volley.indices {
            shell(kinds[index], at: at, spot: volley[index])
            at += 0.62 - Double(index) * 0.028
        }
        at += 0.35
        shell(.kamuro, at: at, spot: .left, primary: .gold)
        shell(.kamuro, at: at + 0.08, spot: .right, primary: .gold)
        shell(.kamuro, at: at + 0.3, spot: .top, primary: .gold)
        shell(.strobe, at: at + 0.9, spot: .highLeft, primary: .silver)
        shell(.strobe, at: at + 1.0, spot: .highRight, primary: .silver)
        return shells
    }

    /// Gold and silver most of the night; willow, palm and crown always gold.
    private static func pick(_ kind: FireworkKind, _ roll: Double) -> FireworkColor {
        switch kind {
        case .willow, .palm, .kamuro: .gold
        case .strobe: .silver
        case .chrysanthemum: colors[3 + Int(roll * 7) % 7]
        default: colors[Int(roll * Double(colors.count)) % colors.count]
        }
    }

    private static func nextSpot(after last: Spot, roll: Double) -> Spot {
        // Mostly across the logo from the last burst, sometimes above it.
        let options: [Spot]
        if last.isLeft {
            options = [.right, .right, .lowRight, .highRight, .top]
        } else if last.isRight {
            options = [.left, .left, .lowLeft, .highLeft, .top]
        } else {
            options = [.left, .right, .lowLeft, .lowRight]
        }
        return options[Int(roll * Double(options.count)) % options.count]
    }

    private static func mirror(_ spot: Spot) -> Spot {
        switch spot {
        case .left: .right
        case .right: .left
        case .lowLeft: .lowRight
        case .lowRight: .lowLeft
        case .highLeft: .highRight
        case .highRight: .highLeft
        case .top: .left
        }
    }

    /// Repeatable noise in 0..<1.
    static func noise(_ a: Int, _ b: Int) -> Double {
        var x = UInt64(bitPattern: Int64(a)) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(bitPattern: Int64(b)) &* 0xC2B2_AE3D_27D4_EB4F
        x ^= x >> 31
        x = x &* 0xD6E8_FEB8_6659_FD93
        x ^= x >> 29
        return Double(x & 0xFF_FFFF) / Double(0x100_0000)
    }
}
