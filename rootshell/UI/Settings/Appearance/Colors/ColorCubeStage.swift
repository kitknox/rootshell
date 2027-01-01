//
//  ColorCubeStage.swift
//  rootshell
//
//  What the Colors header is doing: every change is a curve from where things
//  were, worked out for the moment asked about, so nothing runs while nothing
//  moves.
//

import Foundation
import Observation
import simd

/// What the settings say the scene should look like.
nonisolated struct ColorCubeLook: Equatable, Sendable {
    var palette: TerminalPalette
    var improvesContrast: Bool
    var host: String?
}

@Observable
final class ColorCubeStage {
    private struct Track {
        var from: Double, to: Double, start: TimeInterval, duration: TimeInterval
        func at(_ now: TimeInterval) -> Double { from + (to - from) * ColorCubeStage.ease((now - start) / duration) }
    }

    /// The scene needs drawing until then.
    private(set) var movingUntil: TimeInterval = 0
    private(set) var isMoving = false
    private(set) var isOpen = false
    /// The chosen color, 0...255.
    private(set) var chosen: Int?
    var reduceMotion = false

    @ObservationIgnored private var look: ColorCubeLook
    @ObservationIgnored private var origin: TerminalPalette
    @ObservationIgnored private var dyedAt = -100.0
    @ObservationIgnored private var improved: Bool
    @ObservationIgnored private var sweep = (start: -100.0, duration: 1.0)
    /// Where the cube was let go, how it was spinning (radians a second about a world axis), and
    /// what then tips it onto the nearest face.
    @ObservationIgnored private var spin = (turn: ColorCubePose().turn, velocity: SIMD3<Double>(), landing: simd_quatd(angle: 0, axis: [0, 1, 0]), start: -100.0)
    @ObservationIgnored private var enteredAt: TimeInterval?
    @ObservationIgnored private var opening = (from: 0.0, start: -100.0)
    @ObservationIgnored private var glow: [Int: Track] = [:]
    @ObservationIgnored private var spotlight = Track(from: 0, to: 0, start: 0, duration: 1)
    /// Stays on the screen while the lights come back up.
    @ObservationIgnored private var lastChosen: Int?

    private static let coast = 0.3, landTime = 0.95, linger = 0.9, openTime = 1.5, wave = 0.75, dye = 0.4

    nonisolated private static func ease(_ t: Double) -> Double { let t = min(1, max(0, t)); return t * t * (3 - 2 * t) }

    init(_ look: ColorCubeLook) {
        self.look = look
        origin = look.palette
        improved = look.improvesContrast
    }

    // MARK: Changes

    /// The cube builds itself as it turns into place.
    func enter(at now: TimeInterval) {
        guard !reduceMotion else { return }
        enteredAt = now
        wake(now, for: 1.7)
    }

    func show(_ next: ColorCubeLook, at now: TimeInterval, quickly: Bool = false) {
        guard next != look else { return }
        let shown = palette(at: now)
        if next.improvesContrast != look.improvesContrast {
            improved = look.improvesContrast
            sweep = (now, reduceMotion ? 0.01 : quickly ? 0.5 : 1.1)
            wake(now, for: sweep.duration + Self.linger)
        }
        if next.palette != look.palette {
            origin = shown
            dyedAt = now
            wake(now, for: Self.wave + Self.dye)
        }
        look = next
        wake(now, for: 0.1)
    }

    /// Turns the cube with the finger: about the upright axis and the one running left to right.
    func drag(by angle: SIMD2<Double>, at now: TimeInterval) {
        spin = (simd_normalize(Self.rotation([-angle.y, -angle.x, 0]) * turn(at: now)), .zero, Self.rotation(.zero), now)
        wake(now, for: 0.3)
    }

    /// Lets go: the cube rolls on, then comes down flat on whichever face is nearest.
    func release(velocity: SIMD2<Double>, at now: TimeInterval) {
        var speed = SIMD3(-velocity.y, -velocity.x, 0)
        speed *= reduceMotion ? 0 : min(1, 14 / max(simd_length(speed), 0.001))
        let from = turn(at: now), end = simd_double3x3(Self.rotation(speed * Self.coast) * from)
        let upright = [end.columns.0, end.columns.1, end.columns.2].max { abs($0.y) < abs($1.y) }!
        spin = (from, speed, simd_quatd(from: upright, to: [0, upright.y < 0 ? -1 : 1, 0]), now)
        wake(now, for: 1.9)
    }

    private static func rotation(_ v: SIMD3<Double>) -> simd_quatd {
        let angle = simd_length(v)
        return angle < 1e-9 ? simd_quatd(angle: 0, axis: [0, 1, 0]) : simd_quatd(angle: angle, axis: v / angle)
    }

    private func turn(at now: TimeInterval) -> simd_quatd {
        let age = max(0, now - spin.start)
        let rolled = Self.rotation(spin.velocity * Self.coast * (1 - exp(-age / Self.coast))) * spin.turn
        // Falls faster as it goes, and knocks once on the desk.
        let t = min(1, max(0, (age - 0.1) / Self.landTime))
        let fall = reduceMotion ? Self.ease(t) : t < 0.72 ? pow(t / 0.72, 2.4) : 1 - 0.05 * sin((t - 0.72) / 0.28 * .pi)
        return simd_normalize(Self.rotation(spin.landing.angle == 0 ? .zero : spin.landing.axis * spin.landing.angle * fall) * rolled)
    }

    func setOpen(_ open: Bool, at now: TimeInterval) {
        guard open != isOpen else { return }
        opening = (openness(at: now), now)
        isOpen = open
        wake(now, for: Self.openTime)
    }

    func choose(_ index: Int?, at now: TimeInterval) {
        guard index != chosen else { return }
        if let chosen { glow[chosen] = Track(from: glow[chosen]?.at(now) ?? 1, to: 0, start: now, duration: 0.3) }
        if let index {
            glow[index] = Track(from: glow[index]?.at(now) ?? 0, to: 1, start: now, duration: 0.16)
            lastChosen = index
        }
        glow = glow.filter { $0.value.to == 1 || now - $0.value.start < $0.value.duration }
        chosen = index
        spotlight = Track(from: spotlight.at(now), to: index == nil ? 0 : 1, start: now, duration: 0.3)
        wake(now, for: 0.35)
    }

    private func wake(_ now: TimeInterval, for time: TimeInterval) {
        movingUntil = max(movingUntil, now + time)
        if !isMoving { isMoving = true }
    }

    func settle() { isMoving = false }

    // MARK: Now

    private func openness(at now: TimeInterval) -> Double {
        let target = isOpen ? 1.0 : 0
        guard !reduceMotion else { return target }
        let gone = max(0, now - opening.start) / Self.openTime
        return isOpen ? min(1, opening.from + gone) : max(0, opening.from - gone)
    }

    /// New color enters at the corner nearest the viewer and runs to the far one.
    private static let delays: [Double] = (0..<240).map { index in
        guard index < 216 else { return Double(239 - index) / 23 }
        return Double(15 - index / 36 - index / 6 % 6 - index % 6) / 15
    }

    private func dyed(_ delay: Double, at now: TimeInterval) -> Double {
        min(1, max(0, (now - dyedAt - (reduceMotion ? 0 : delay * Self.wave)) / Self.dye))
    }

    private func palette(at now: TimeInterval) -> TerminalPalette {
        guard now - dyedAt < Self.wave + Self.dye else { return look.palette }
        let page = Self.ease(dyed(0.4, at: now))
        return TerminalPalette(
            background: origin.background.mix(look.palette.background, page),
            foreground: origin.foreground.mix(look.palette.foreground, page),
            colors: (0..<256).map { index in
                origin.colors[index].mix(look.palette.colors[index], index < 16 ? page : Self.ease(dyed(Self.delays[index - 16], at: now)))
            })
    }

    func frame(at now: TimeInterval) -> ColorCubeFrame {
        var frame = ColorCubeFrame(palette: palette(at: now))
        let open = openness(at: now), age = enteredAt.map { now - $0 } ?? 100
        let arriving = age < 1.7 ? 1.5 * exp(-age * 3.4) * (1 - Self.ease((age - 1.2) / 0.5)) : 0
        frame.pose = ColorCubePose(turn: Self.rotation([0, arriving, 0]) * turn(at: now), open: open)
        let light = spotlight.at(now)
        frame.dim = light * (0.5 - 0.2 * open)

        let isDyeing = now - dyedAt < Self.wave + Self.dye && !reduceMotion
        for index in 0..<240 {
            if age < 1.7 {
                // A little past full size on the way up, from the desk.
                let layer = index < 216 ? Double(index / 36) / 5 : 0
                let t = min(1, max(0, (age - 0.55 * layer - 0.35 * (1 - Self.delays[index])) / 0.5))
                frame.sizes[index] = max(0.001, 1 - pow(1 - t, 3) * (1 - 1.2 * t))
            }
            if isDyeing, origin.colors[index + 16] != look.palette.colors[index + 16] {
                frame.sizes[index] *= 1 - 0.22 * sin(dyed(Self.delays[index], at: now) * .pi)
            }
        }
        for (index, track) in glow where index >= 16 {
            frame.sizes[index - 16] *= 1 + (ColorCubeScene.chosen - 1) * track.at(now)
        }
        // With a color chosen the other text is dim. It comes up while the light crosses, or there
        // would be nothing to see the change on, and then steps back again.
        let crossing = now - sweep.start
        let lift = min(Self.ease(crossing / 0.2), 1 - Self.ease((crossing - sweep.duration - Self.linger + 0.4) / 0.4))
        frame.terminal = .init(
            improves: look.improvesContrast, improved: improved, sweep: min(1, max(0, (now - sweep.start) / sweep.duration)),
            chosen: light > 0 ? lastChosen : nil, spotlight: light * (1 - lift), brightness: 1 - Self.ease(open / 0.85), host: look.host)
        return frame
    }
}
