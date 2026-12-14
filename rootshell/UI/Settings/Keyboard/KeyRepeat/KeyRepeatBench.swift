//
//  KeyRepeatBench.swift
//  rootshell
//
//  The state behind the Key Repeat scene: which drawn keys are down, where
//  the fingers are, and the line on the drawn screen. A scripted hand types
//  while nobody else does; a real hardware key or a touch on a drawn key
//  takes over, and prints with the timing it really got.
//

import Foundation
import Observation

/// A fingertip over the board: key units across and deep, and its height above the keycap it is over.
nonisolated struct KeyRepeatTip: Equatable, Sendable {
    var x: Double
    var z: Double
    var lift: Double
}

nonisolated struct KeyRepeatHand: Equatable, Sendable {
    /// How far the hand has slid from the home row, in key units.
    var dx = 0.0
    var dz = 0.0
    /// How far the knuckles ride above or below their resting height.
    var dy = 0.0
    /// Thumb, then index out to pinky.
    var tips: [KeyRepeatTip]
}

/// One line of the drawn terminal's scrollback.
nonisolated enum KeyRepeatLine: Equatable, Sendable {
    case command(String)
    case output(String)
}

/// Everything one drawn frame shows.
nonisolated struct KeyRepeatFrame: Equatable, Sendable {
    var now: Double
    var timing: KeyRepeatTiming
    var history: [KeyRepeatLine] = []
    var text: [String] = []
    var cursor = 0
    /// Key travel per key, 0 up to 1 down.
    var travel: [Double] = Array(repeating: 0, count: KeyRepeatKeyboard.keys.count)
    /// Each character sent: the key and when.
    var pulses: [Pulse] = []
    var held: Int?
    /// Seconds the held key has been down.
    var heldFor = 0.0
    var isRepeating = false
    /// Seconds since the last character.
    var strikeAge = 10.0
    var left = KeyRepeatHand(tips: [])
    var right = KeyRepeatHand(tips: [])
    var isLive = false

    struct Pulse: Equatable, Sendable {
        var key: Int
        var time: Double
        var isFirst: Bool
    }
}

/// Where fingers rest and how they reach, shared by the bench and its stills.
nonisolated enum KeyRepeatReach {
    static func keyCenter(_ index: Int) -> (x: Double, z: Double) {
        let key = KeyRepeatKeyboard.keys[index]
        return (key.centerX, Double(KeyRepeatKeyboard.rows - 1 - key.row) + 0.5)
    }

    static func home(_ finger: KeyRepeatFinger) -> (x: Double, z: Double) {
        switch finger {
        case .leftThumb: return (5.95, 0.36)
        case .rightThumb: return (7.55, 0.36)
        default: return keyCenter(KeyRepeatKeyboard.home(finger))
        }
    }

    static func fingers(left: Bool) -> [KeyRepeatFinger] {
        left ? [.leftThumb, .leftIndex, .leftMiddle, .leftRing, .leftPinky]
             : [.rightThumb, .rightIndex, .rightMiddle, .rightRing, .rightPinky]
    }

    /// Where on its key a fingertip lands, from the key's middle: longer fingers further up it,
    /// so the tips make the arc a hand's do.
    static func landing(_ finger: KeyRepeatFinger) -> Double {
        [0, -0.17, 0.1, -0.02, -0.28][finger.slot]
    }

    /// How far a finger stretches before the whole hand has to move.
    static let stretch = 1.05

    /// Tip targets for one hand when `pressing` (a key index) is under one of its fingers.
    static func targets(left: Bool, pressing: Int?) -> KeyRepeatHand {
        var hand = KeyRepeatHand(tips: [])
        var active: KeyRepeatFinger?
        if let pressing {
            let finger = KeyRepeatKeyboard.keys[pressing].finger
            if finger.isLeft == left {
                active = finger
                let from = home(finger), to = keyCenter(pressing)
                let dx = to.x - from.x, dz = to.z - from.z
                let reach = (dx * dx + dz * dz).squareRoot()
                if reach > stretch {
                    hand.dx = dx * (reach - stretch) / reach
                    hand.dz = dz * (reach - stretch) / reach
                }
            }
        }
        let moved = (hand.dx * hand.dx + hand.dz * hand.dz).squareRoot()
        for finger in fingers(left: left) {
            let rest = home(finger)
            if finger == active, let pressing {
                let to = keyCenter(pressing)
                hand.tips.append(KeyRepeatTip(x: to.x, z: to.z + landing(finger), lift: 0))
            } else {
                // A hand away from home hovers; at home it rests on the keys.
                let hover = min(0.34, moved * 0.3) + (active == nil ? 0 : 0.05)
                hand.tips.append(KeyRepeatTip(x: rest.x + hand.dx, z: rest.z + hand.dz + landing(finger),
                                              lift: (finger.isThumb ? 0.1 : 0.03) + hover))
            }
        }
        return hand
    }
}

nonisolated extension KeyRepeatFrame {
    /// A representative moment for Reduce Motion: J held, a run already typed.
    static func still(timing: KeyRepeatTiming, now: Double = 0) -> KeyRepeatFrame {
        var frame = KeyRepeatFrame(now: now, timing: timing)
        let key = KeyRepeatKeyboard.index(legend: "J") ?? 0
        frame.history = KeyRepeatBench.openingHistory
        frame.text = Array(repeating: "j", count: timing.isEnabled ? 14 : 1)
        frame.cursor = frame.text.count
        frame.travel[key] = 1
        frame.held = key
        frame.heldFor = timing.delay + timing.interval * 13
        frame.isRepeating = timing.isEnabled
        frame.left = KeyRepeatReach.targets(left: true, pressing: nil)
        frame.right = KeyRepeatReach.targets(left: false, pressing: key)
        return frame
    }
}

/// A value on a spring: it overshoots a little and settles, as a finger does.
private nonisolated struct KeyRepeatSpring {
    var value: Double
    var velocity = 0.0

    /// `frequency` in radians a second; `damping` below 1 lets it overshoot.
    mutating func step(to target: Double, frequency: Double, damping: Double, dt: Double) {
        velocity += (frequency * frequency * (target - value) - 2 * damping * frequency * velocity) * dt
        value += velocity * dt
    }
}

/// One hand in motion: the hand itself and each fingertip on its own spring,
/// so a reach has weight and the neighbours of a moving finger go with it a little.
private nonisolated struct HandMotion {
    let isLeft: Bool
    private var dx = KeyRepeatSpring(value: 0)
    private var dz = KeyRepeatSpring(value: 0)
    private var dy = KeyRepeatSpring(value: 0)
    private var x: [KeyRepeatSpring]
    private var z: [KeyRepeatSpring]
    private var lift: [KeyRepeatSpring]

    init(isLeft: Bool) {
        self.isLeft = isLeft
        let rest = KeyRepeatReach.targets(left: isLeft, pressing: nil)
        x = rest.tips.map { KeyRepeatSpring(value: $0.x) }
        z = rest.tips.map { KeyRepeatSpring(value: $0.z) }
        lift = rest.tips.map { KeyRepeatSpring(value: $0.lift) }
    }

    var pose: KeyRepeatHand {
        KeyRepeatHand(dx: dx.value, dz: dz.value, dy: dy.value,
                      tips: x.indices.map { KeyRepeatTip(x: x[$0].value, z: z[$0].value, lift: max(0, lift[$0].value)) })
    }

    mutating func step(pressing: Int?, hover: Double, isDown: Bool, now: Double, dt: Double) {
        let target = KeyRepeatReach.targets(left: isLeft, pressing: pressing)
        var active: Int?
        if let pressing {
            let finger = KeyRepeatKeyboard.keys[pressing].finger
            if finger.isLeft == isLeft { active = finger.slot }
        }
        let rest = KeyRepeatReach.targets(left: isLeft, pressing: nil)
        // The hand rides up while it travels and settles as a finger bears down.
        let slide = ((target.dx - dx.value) * (target.dx - dx.value) + (target.dz - dz.value) * (target.dz - dz.value)).squareRoot()
        let bearing = active != nil && isDown ? -0.07 : 0
        dx.step(to: target.dx, frequency: 17, damping: 0.82, dt: dt)
        dz.step(to: target.dz, frequency: 17, damping: 0.82, dt: dt)
        dy.step(to: min(0.3, slide * 0.3) + bearing + 0.02 * sin(now * 0.7 + (isLeft ? 0 : 1.7)), frequency: 20, damping: 0.7, dt: dt)

        for index in x.indices {
            var goal = target.tips[index]
            if index == active {
                // A finger crosses to its key in an arc, not along the keytops.
                let away = ((goal.x - x[index].value) * (goal.x - x[index].value) + (goal.z - z[index].value) * (goal.z - z[index].value)).squareRoot()
                goal.lift = isDown ? min(0.3, away * 0.5) : max(hover, min(0.45, away * 0.55))
            } else if let active, !([0, active].contains(index)) || (active == 0 && index != 0) {
                // Fingers are not independent: the ones beside a moving finger follow it part of the way.
                let near = abs(index - active) == 1 ? 0.3 : 0.12
                let from = rest.tips[active], to = target.tips[active]
                goal.x += (to.x - target.dx - from.x) * near
                goal.z += (to.z - target.dz - from.z) * near
                goal.lift += max(0, lift[active].value - 0.05) * near + (isDown ? 0.02 : 0)
            }
            // Resting hands are never perfectly still.
            goal.lift += 0.012 * (1 + sin(now * 1.3 + Double(index) * 1.9 + (isLeft ? 0.4 : 2.2)))
            let quick = index == active
            x[index].step(to: goal.x, frequency: quick ? 30 : 22, damping: 0.8, dt: dt)
            z[index].step(to: goal.z, frequency: quick ? 30 : 22, damping: 0.8, dt: dt)
            lift[index].step(to: goal.lift, frequency: quick && isDown ? 46 : 26, damping: quick && isDown ? 0.85 : 0.55, dt: dt)
        }
    }
}

@MainActor
@Observable
final class KeyRepeatBench {
    enum Source { case demo, touch, hardware }

    /// Someone is typing, or stopped a moment ago.
    private(set) var isLive = false

    @ObservationIgnored private var timing = KeyRepeatTiming.defaultHardware
    @ObservationIgnored private var history = KeyRepeatBench.openingHistory
    @ObservationIgnored private var text: [String] = []
    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var travel = Array(repeating: 0.0, count: KeyRepeatKeyboard.keys.count)
    @ObservationIgnored private var down: [Hold] = []
    @ObservationIgnored private var pulses: [KeyRepeatFrame.Pulse] = []
    @ObservationIgnored private var left = HandMotion(isLeft: true)
    @ObservationIgnored private var right = HandMotion(isLeft: false)
    @ObservationIgnored private var lastFrame: Double?

    @ObservationIgnored private var demo = Demo()
    @ObservationIgnored private var liveQuietUntil = 0.0
    @ObservationIgnored private var touchTimer: Timer?
    @ObservationIgnored private var liveEndTask: Task<Void, Never>?

    private struct Hold {
        var key: Int
        var source: Source
        var downAt: Double
        var fires = 0
        var lastFire: Double
    }

    /// The scripted hand: reach for a key, hold it, let go, rest.
    private struct Demo {
        var step = 0
        /// The key being reached for or held.
        var key: Int?
        var pressAt = 0.0
        var releaseAt: Double?
        var nextAt: Double?
    }

    nonisolated static let openingHistory: [KeyRepeatLine] = [
        .command("git status"),
        .output("On branch main, nothing to commit"),
    ]

    private static let demoLetters = ["J", "F", "K", "D", "L", "S"]
    private static var clock: Double { Date.timeIntervalSinceReferenceDate }

    // MARK: Frames

    /// The frame for `now`, advancing the scripted hand and every moving part to it.
    func frame(at now: Double, timing: KeyRepeatTiming) -> KeyRepeatFrame {
        self.timing = timing
        let dt: Double
        if let lastFrame, now > lastFrame, now - lastFrame < 0.5 {
            dt = now - lastFrame
        } else {
            // First frame, or back from a pause: no burst of missed repeats.
            dt = 0
            down.removeAll { $0.source == .demo }
            demo = Demo(step: demo.step, nextAt: now + 0.7)
        }
        lastFrame = now
        runDemo(now: now)
        pulses.removeAll { now - $0.time > 1.6 }

        func approach(_ value: inout Double, _ target: Double, rate: Double) {
            value += (target - value) * (1 - exp(-dt * rate))
        }
        for index in travel.indices {
            let isDown = down.contains { $0.key == index }
            approach(&travel[index], isDown ? 1 : 0, rate: isDown ? 60 : 34)
        }
        // The newest key down is the one a finger is on; the scripted hand also reaches before it presses.
        let reaching = down.last?.key ?? demo.key
        // A scripted finger hovers over its key, then comes down just ahead of the press.
        let hover = down.isEmpty && demo.key != nil ? min(0.42, max(0, (demo.pressAt - now - 0.045) * 5)) : 0
        let steps = max(1, Int((dt * 240).rounded(.up)))
        for _ in 0..<steps where dt > 0 {
            left.step(pressing: reaching, hover: hover, isDown: !down.isEmpty, now: now, dt: dt / Double(steps))
            right.step(pressing: reaching, hover: hover, isDown: !down.isEmpty, now: now, dt: dt / Double(steps))
        }

        var frame = KeyRepeatFrame(now: now, timing: timing)
        frame.history = history
        frame.text = text
        frame.cursor = cursor
        frame.travel = travel
        frame.pulses = pulses
        if let hold = down.last {
            frame.held = hold.key
            frame.heldFor = now - hold.downAt
            frame.isRepeating = hold.fires > 0
            frame.isLive = hold.source != .demo
        }
        frame.strikeAge = pulses.last.map { now - $0.time } ?? 10
        frame.left = left.pose
        frame.right = right.pose
        return frame
    }

    private func runDemo(now: Double) {
        guard now >= liveQuietUntil, !down.contains(where: { $0.source != .demo }) else { return }
        if let key = demo.key {
            if down.isEmpty {
                // Reaching: the key goes down when the finger arrives.
                guard now >= demo.pressAt else { return }
                keyDown(key, source: .demo, at: demo.pressAt)
                let erasing = KeyRepeatKeyboard.keys[key].action == .backspace
                let run = timing.isEnabled ? min(max(timing.interval * 16, 0.5), 1.15) : 0.5
                // An erase lasts until the line is gone, within reason.
                let erase = timing.isEnabled ? min(timing.interval * Double(text.count + 1), 2.6) + 0.12 : 0.5
                demo.releaseAt = demo.pressAt + (timing.isEnabled ? timing.delay : 0) + (erasing ? erase : run)
                return
            }
            guard let releaseAt = demo.releaseAt else { return }
            if timing.isEnabled {
                while let hold = down.last, hold.fires < 400 {
                    let due = hold.fires == 0 ? hold.downAt + timing.delay : hold.lastFire + timing.interval
                    guard due <= min(now, releaseAt) else { break }
                    fire(at: due)
                }
            }
            if now >= releaseAt {
                keyUp(key, at: releaseAt)
                demo.key = nil
                demo.releaseAt = nil
                demo.nextAt = releaseAt + 0.75
            }
            return
        }
        guard let nextAt = demo.nextAt else { demo.nextAt = now + 0.7; return }
        guard now >= nextAt else { return }
        // Letters and erasing take turns; a line the erase could not finish is entered.
        let erasing = demo.step % 2 == 1
        let legend: String
        if erasing {
            legend = text.count > 60 ? "⏎" : "⌫"
        } else {
            legend = text.isEmpty ? Self.demoLetters[(demo.step / 2) % Self.demoLetters.count] : "⌫"
        }
        demo.step += 1
        demo.key = KeyRepeatKeyboard.index(legend: legend)
        demo.pressAt = now + 0.3
    }

    // MARK: Events

    private func keyDown(_ key: Int, source: Source, at time: Double) {
        down.removeAll { $0.key == key }
        down.append(Hold(key: key, source: source, downAt: time, lastFire: time))
        send(key, at: time, isFirst: true)
    }

    /// The newest key down repeats.
    private func fire(at time: Double) {
        guard var hold = down.last else { return }
        hold.fires += 1
        hold.lastFire = time
        down[down.count - 1] = hold
        send(hold.key, at: time, isFirst: false)
    }

    private func keyUp(_ key: Int, at time: Double) {
        down.removeAll { $0.key == key }
    }

    /// One character from `key` reaches the drawn terminal.
    private func send(_ key: Int, at time: Double, isFirst: Bool) {
        pulses.append(KeyRepeatFrame.Pulse(key: key, time: time, isFirst: isFirst))
        switch KeyRepeatKeyboard.keys[key].action {
        case .insert(let string):
            text.insert(string, at: cursor)
            cursor += 1
            // A very long run scrolls off rather than growing without end.
            if text.count > 400 { text.removeFirst(100); cursor = max(0, cursor - 100) }
        case .backspace:
            guard cursor > 0 else { return }
            text.remove(at: cursor - 1)
            cursor -= 1
        case .left: cursor = max(0, cursor - 1)
        case .right: cursor = min(text.count, cursor + 1)
        case .enter:
            let command = text.joined()
            history.append(.command(command))
            if !command.trimmingCharacters(in: .whitespaces).isEmpty {
                let name = command.split(separator: " ").first.map(String.init) ?? command
                history.append(.output("zsh: command not found: \(name.prefix(24))"))
            }
            if history.count > 8 { history.removeFirst(history.count - 8) }
            text = []
            cursor = 0
        case .none: break
        }
    }

    // MARK: Live input

    private func beginLive() {
        liveEndTask?.cancel()
        // The scripted hand lets go at once.
        if down.contains(where: { $0.source == .demo }) || demo.key != nil {
            down.removeAll { $0.source == .demo }
            demo.key = nil
            demo.releaseAt = nil
        }
        if !isLive { isLive = true }
    }

    private func endLive() {
        guard !down.contains(where: { $0.source != .demo }) else { return }
        // The scripted hand waits while the screen still shows the person's run.
        liveQuietUntil = Self.clock + 3
        demo.nextAt = liveQuietUntil
        liveEndTask?.cancel()
        liveEndTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.down.isEmpty else { return }
            self.isLive = false
        }
    }

    /// A finger on a drawn key, repeating on the same kind of timers real keys use.
    func touchDown(key: Int) {
        let timing = timing
        beginLive()
        touchTimer?.invalidate()
        touchTimer = nil
        down.removeAll { $0.source == .touch }
        keyDown(key, source: .touch, at: Self.clock)
        guard timing.isEnabled, KeyRepeatKeyboard.keys[key].repeats else { return }
        touchTimer = Timer.scheduledTimer(withTimeInterval: timing.delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.down.last?.source == .touch else { return }
                self.fire(at: Self.clock)
                self.touchTimer = Timer.scheduledTimer(withTimeInterval: timing.interval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.down.last?.source == .touch else { return }
                        self.fire(at: Self.clock)
                    }
                }
            }
        }
    }

    func touchUp() {
        touchTimer?.invalidate()
        touchTimer = nil
        guard down.contains(where: { $0.source == .touch }) else { return }
        down.removeAll { $0.source == .touch }
        endLive()
    }

    /// A hardware key went down; its repeats arrive through `hardwareRepeat`.
    func hardwareDown(key: Int) {
        beginLive()
        keyDown(key, source: .hardware, at: Self.clock)
    }

    func hardwareRepeat(key: Int) {
        guard down.last?.key == key, down.last?.source == .hardware else { return }
        fire(at: Self.clock)
    }

    func hardwareUp(key: Int) {
        guard down.contains(where: { $0.key == key && $0.source == .hardware }) else { return }
        keyUp(key, at: Self.clock)
        endLive()
    }

    func stop() {
        liveEndTask?.cancel()
        touchTimer?.invalidate()
        touchTimer = nil
        down.removeAll()
        demo.key = nil
        demo.releaseAt = nil
        lastFrame = nil
        if isLive { isLive = false }
    }
}
