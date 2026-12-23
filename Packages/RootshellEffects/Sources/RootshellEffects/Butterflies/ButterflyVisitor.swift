// ButterflyVisitor.swift
// rootshell
// One butterfly's flight. Its route gives the way; wing beats, wander, the
// stem it lands on and whatever it steers around are laid over that.

import Foundation
import simd

struct ButterflyVisitor: Identifiable {
    let id: Int
    private(set) var species: ButterflySpecies
    private(set) var pigments: ButterflyPigments
    /// Counts changes of colour, so its wings are painted again.
    private(set) var coat = 0
    /// Forewing length in points.
    let size: Double
    let route: ButterflyRoute
    /// Seconds of rest on the flower.
    let restTime: Double
    /// Cruising speed in points a second.
    let cruise: Double
    let seed: Double

    /// Slow wing strokes and long glides instead of a full flutter.
    var calm: Bool
    /// Holds its glide: no beats, no wander.
    var still: Bool

    private(set) var pose = ButterflyPose()
    private(set) var motes: [Mote] = []
    private(set) var position = SIMD2<Double>.zero
    /// Where its own flight takes it, in points.
    private(set) var way = SIMD2<Double>.zero
    /// The bare route under that. Forces are read here, so wing beats and
    /// wander can't make it tremble between two lines of text.
    private(set) var lane = SIMD2<Double>.zero
    private(set) var velocity = SIMD2<Double>.zero
    private(set) var isGone = false
    private(set) var isResting = false
    /// Set for the frame in which it lands or lifts off.
    private(set) var touchdown = false
    private(set) var liftoff = false

    /// Push away from its way, from text, the cursor and other butterflies.
    var push = SIMD2<Double>.zero
    private var pushSpeed = SIMD2<Double>.zero
    var alarm = 0.0

    // Route
    private var wait: Double
    private var travelled = 0.0
    private var hold = 0.0          // 0 flying, 1 standing on the flower
    private var rested: Double?
    private var landed = false
    private var age = 0.0

    // Attitude
    private var yaw: Double
    private var yawSpeed = 0.0
    private var roll = 0.0
    private var seatTurn: Double
    private var seatTurnGoal: Double
    private var nextStep = 2.5

    // Wings
    private var beatPhase = 0.0
    private var beating = 0.0
    private var beatsLeft: Double
    private var glideLeft = 0.0
    private var rise = 0.0
    private var fan = 0.35
    private var random: SplitMix

    struct Mote {
        var position: SIMD2<Double>
        var velocity: SIMD2<Double>
        var age = 0.0
        var life: Double
        var size: Double
        var twinkle: Double
        var color: SIMD3<Float>
    }

    static let tilt = 50.0 * .pi / 180

    init(id: Int, species: ButterflySpecies, pigments: ButterflyPigments, size: Double, route: ButterflyRoute,
         wait: Double, restTime: Double, cruise: Double, fromLeft: Bool, calm: Bool, still: Bool, seed: UInt64) {
        self.id = id; self.species = species; self.pigments = pigments; self.size = size; self.route = route
        self.wait = wait; self.restTime = restTime; self.cruise = cruise; self.calm = calm; self.still = still
        random = SplitMix(seed: seed)
        self.seed = Double(random.unit()) * 100
        yaw = fromLeft ? 0 : .pi
        beatsLeft = 4
        seatTurn = (fromLeft ? -1 : 1) * (0.95 + 0.40 * Double(random.unit()))
        seatTurnGoal = seatTurn
        pose.size = size
        pose.presence = 0
    }

    var isAbroad: Bool { wait <= 0 }
    /// How firmly it stands on the flower, 0 in the air.
    var grip: Double { Self.ease(hold) }
    /// Off the flower and well clear of the way out.
    var isFree: Bool { isAbroad && hold < 0.01 && travelled > size * 2 && travelled < route.length - size * 4 }
    /// Seconds until it reaches the flower at its usual pace; nil once it has been.
    var arrival: Double? {
        guard let landing = route.landing, !landed else { return nil }
        return wait + (landing - travelled) / cruise
    }
    var isBeating: Bool { beating > 0.02 || (hold > 0.01 && hold < 0.99) }

    mutating func recolor(_ species: ButterflySpecies, _ pigments: ButterflyPigments) {
        self.species = species
        self.pigments = pigments
        coat += 1
    }

    /// Holds it off screen a little longer.
    mutating func delay(_ time: Double) { wait += time }

    /// Leaves the flower early.
    mutating func startle() {
        if rested != nil { rested = restTime }
        alarm = max(alarm, 1)
    }

    /// Moves it along its way, before its neighbours have had their say.
    mutating func advance(_ dt: Double, width: Double, floor: Double, flower: ButterflyFlower?) {
        touchdown = false
        liftoff = false
        if wait > 0 {
            wait -= dt
            if wait > 0 { return }
        }
        age += dt
        alarm *= exp(-dt / 0.7)
        steerWings(dt)

        // Along the way, slowing over the flower and pushing off from it again.
        let landing = flower == nil ? nil : route.landing
        let brake = size * 1.5, reach = size * 1.05
        var pace = cruise * (0.86 + 0.26 * beating + 0.8 * alarm)
        if let landing, !landed {
            let left = landing - travelled
            pace *= min(max((left / brake).squareRoot(), 0.28), 1)
            travelled = min(travelled + pace * dt, landing)
            hold = Self.ease(1 - (landing - travelled) / reach)
            if hold > 0.995 { landed = true; rested = 0; isResting = true; hold = 1; touchdown = true }
        } else if let waited = rested {
            rested = waited + dt
            if waited >= restTime {
                rested = nil
                isResting = false
                liftoff = true
                beating = max(beating, 0.6)
                beatsLeft = calm ? 4 : 9
                scatter(from: way, count: still ? 0 : 12, spread: 34, color: SIMD3(1.0, 0.72, 0.22), life: 2.2)
            }
        } else {
            if landed, hold > 0 { hold = max(hold - dt / 0.9, 0) }
            travelled += pace * (1 - 0.8 * Self.ease(hold)) * dt
        }
        if travelled >= route.length { isGone = true }

        let place = route.place(at: travelled)
        var free = SIMD2(place.x * width, place.y * floor)
        if !still {
            // Butterflies never fly straight: a slow meander, and a jink on top when fluttering.
            let clock = age * (calm ? 0.55 : 1), amount = size * (calm ? 0.26 : 0.36)
            free.x += amount * (sin(clock * 0.9 + seed) + 0.5 * sin(clock * 1.7 + seed * 2.3))
            free.y += amount * (sin(clock * 1.13 + seed * 1.7) + 0.5 * sin(clock * 2.03 + seed * 0.7))
            if !calm {
                let jink = size * 0.07 * beating
                free.x += jink * sin(age * 5.1 + seed * 3)
                free.y += jink * sin(age * 6.3 + seed * 5)
            }
            // Beats lift it, glides let it sink, and the body bobs against every stroke.
            rise += ((beating - 0.45) * size * 0.55 - rise) * (1 - exp(-dt / 0.9))
            // Quicker beats leave less time to rise and fall.
            let bob = size * (calm ? 0.055 : 0.085 * pow(5 / species.beat, 1.6)) * beating * sin(beatPhase)
            free.y += bob - rise
        }
        let anchor = flower.map { stand(on: $0, width: width, floor: floor) } ?? free
        lane = SIMD2(place.x * width, place.y * floor)
        way = free + (anchor - free) * grip
        // Standing on something firm, it no longer gives way.
        pushSpeed *= 1 - grip
        push *= 1 - grip
    }

    /// Springs the push toward zero under the forces of the frame.
    mutating func yield(to force: SIMD2<Double>, _ dt: Double, limit: Double) {
        let steps = max(Int((dt / 0.034).rounded(.up)), 1), h = dt / Double(steps)
        for _ in 0..<steps {
            pushSpeed += (force - push * 6 - pushSpeed * 4) * h
            let speed = simd_length(pushSpeed)
            if speed > 220 { pushSpeed *= 220 / speed }
            push += pushSpeed * h
            let far = simd_length(push)
            if far > limit {
                push *= limit / far
                let out = push / limit, along = simd_dot(pushSpeed, out)
                if along > 0 { pushSpeed -= out * along }
            }
        }
    }

    // MARK: Wings

    private mutating func steerWings(_ dt: Double) {
        let rate = (calm ? species.beat * 0.20 : species.beat) * (1 + 0.35 * min(alarm, 1))
        var goal = 0.0
        if !still, hold < 0.98 {
            if hold > 0.05 || alarm > 0.35 { beatsLeft = max(beatsLeft, 0.5) }
            if beatsLeft > 0 {
                goal = 1
                beatsLeft -= rate * dt
                if beatsLeft <= 0 { glideLeft = calm ? 1.6 + 2.6 * Double(random.unit()) : 0.35 + 1.1 * Double(random.unit()) }
            } else {
                glideLeft -= dt
                if glideLeft <= 0 { beatsLeft = (calm ? 1.6 : 3.5) + (calm ? 2.0 : 6.0) * Double(random.unit()) }
            }
        }
        beating += (goal - beating) * (1 - exp(-dt * rate * 0.9))
        if beating > 0.01 { beatPhase += dt * rate * 2 * .pi * (0.35 + 0.65 * min(beating * 1.5, 1)) }
        if beatPhase > 200 * .pi { beatPhase -= 200 * .pi }
    }

    /// Wing angle above level at a point in the beat.
    private func stroke(_ phase: Double) -> Double {
        let beat = phase + 0.28 * sin(phase)
        let reach = (calm ? 0.62 : 0.86) * (1 + 0.12 * min(alarm, 1))
        let glide = 0.24 + 0.05 * sin(age * 1.4 + seed)
        return glide + (0.40 + reach * cos(beat) - glide) * beating
    }

    // MARK: Attitude

    private func stand(on flower: ButterflyFlower, width: Double, floor: Double) -> SIMD2<Double> {
        let out = flower.face.act(SIMD3(0, 0, 1))
        return flower.seat(width: width, floor: floor) + SIMD2(Double(out.x), -Double(out.y)) * 0.150 * size
    }

    /// Settles at its final place and works out how it is held from how it got there.
    mutating func settle(at place: SIMD2<Double>, _ dt: Double, flower: ButterflyFlower?, depth: Double) {
        guard isAbroad else { pose.presence = 0; return }
        if pose.presence > 0, dt > 0 { velocity += ((place - position) / dt - velocity) * (1 - exp(-dt / 0.16)) }
        position = place
        // Facing follows where it is going, not every bob on the way, and never
        // faster than a butterfly can turn.
        let steady = velocity * SIMD2(1, -0.85), speed = simd_length(steady)
        var astray = speed > 1 ? remainder(atan2(steady.y, steady.x) - yaw, 2 * .pi) : 0
        var sure = min(speed / (size * 0.35), 1)
        if hold > 0, let flower {
            // Coming in it turns to face as it will sit, and leaves facing as it sat.
            if rested == nil, !landed, hold < 0.02 { chooseSeat() }
            astray = remainder(ButterflyPoseMath.yaw(of: flower.face * simd_quatf(angle: Float(seatTurn), axis: SIMD3(0, 0, 1)), tilt: Self.tilt) - yaw, 2 * .pi)
            sure = 1
        }
        // Facing nearly the wrong way, it keeps turning to the side it has begun.
        if abs(astray) > 2.4, astray * yawSpeed < 0 { astray -= 2 * .pi * (astray < 0 ? -1 : 1) }
        let swift = calm ? 1.9 : 3.4
        let wanted = min(max(astray * (calm ? 1.7 : 2.8), -swift), swift) * sure
        yawSpeed += (wanted - yawSpeed) * (1 - exp(-dt / 0.22))
        yaw = remainder(yaw + yawSpeed * dt, 2 * .pi)
        roll += (min(max(-yawSpeed * 0.42, -0.55), 0.55) - roll) * (1 - exp(-dt / 0.25))

        let away = sin(yaw), nod = 0.10 * beating * sin(beatPhase + 0.6)
        // Nose up more when heading off, so the wings always show their faces.
        let pitch = 0.20 + 0.22 * away + 0.10 * beating + nod
        var turn = ButterflyPoseMath.turn(yaw: yaw, pitch: pitch, roll: roll, tilt: Self.tilt)
        pose.stroke = stroke(beatPhase)
        pose.hindStroke = stroke(beatPhase - 0.42) - 0.04
        // Tips trail the stroke: up on the way down, down on the way up.
        let sweep = sin(beatPhase + 0.28 * sin(beatPhase)) * (1 + 0.28 * cos(beatPhase)) * beating
        pose.flex = sweep * (calm ? 0.34 : 0.55)
        pose.bank = roll * 0.10
        pose.foreSweep = -0.10 - 0.10 * (1 - beating) + 0.07 * beating * cos(beatPhase)
        pose.hindSweep = 0.05
        pose.droop = 0.30 + 0.22 * beating * -sin(beatPhase + 0.5)
        pose.ripple = 0.05 * beating
        pose.altitude = 1

        if hold > 0, let flower {
            let grip = grip
            let sat = flower.face * simd_quatf(angle: Float(seatTurn), axis: SIMD3(0, 0, 1))
            // Up on its toes at first, then level on the bloom.
            turn = simd_slerp(turn, sat * simd_quatf(angle: 0.10, axis: SIMD3(1, 0, 0)), Float(grip))
            perch(dt)
            func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * grip }
            let folded = 0.08 + 1.38 * fan
            pose.stroke = mix(pose.stroke, folded)
            pose.hindStroke = mix(pose.hindStroke, folded - 0.05)
            pose.flex = mix(pose.flex, 0)
            pose.foreSweep = mix(pose.foreSweep, -0.05 - 0.26 * fan)
            pose.hindSweep = mix(pose.hindSweep, 0.02)
            pose.droop = mix(pose.droop, 0.15)
            pose.altitude = mix(1, 0.22)
        }
        pose.legs = Self.ease(min(max((hold - 0.15) / 0.6, 0), 1))
        let sipping = rested.map { min($0 - 0.9, restTime - $0 - 0.7) } ?? 0
        pose.tongue += (min(max(sipping, 0), 1) - pose.tongue) * (1 - exp(-dt / 0.25))
        pose.turn = turn
        pose.size = size * depth
        pose.center = position
        pose.presence = 1
        shed(dt)
    }

    /// Picks the side of the bloom that takes the least turning, so it always
    /// sits across the view with its wings on show.
    private mutating func chooseSeat() {
        let side = cos(yaw) >= 0 ? -1.0 : 1.0
        seatTurn = side * (0.95 + 0.40 * Double(random.unit()))
        seatTurnGoal = seatTurn
    }

    /// On the flower: wings fan slowly, and now and then it shifts round.
    private mutating func perch(_ dt: Double) {
        let time = rested ?? 0
        let cycle = 0.5 + 0.5 * cos(time * 2 * .pi / 4.6 + 0.5)
        // Dwell at both ends: shut to rest, open to bask.
        let goal = rested == nil ? 0.75 : Self.ease(Self.ease(cycle))
        fan += (goal - fan) * (1 - exp(-dt / 0.28))
        nextStep -= dt
        if nextStep <= 0, rested != nil {
            nextStep = 2.6 + 2.8 * Double(random.unit())
            let side = seatTurnGoal < 0 ? -1.0 : 1.0
            seatTurnGoal = side * (0.80 + 0.65 * Double(random.unit()))
        }
        seatTurn += (seatTurnGoal - seatTurn) * (1 - exp(-dt / 0.35))
    }

    // MARK: Dust

    /// A few scales come loose on the downstroke and drift.
    private mutating func shed(_ dt: Double) {
        for i in motes.indices.reversed() {
            motes[i].age += dt
            if motes[i].age >= motes[i].life { motes.remove(at: i); continue }
            motes[i].velocity *= exp(-dt / 0.6)
            motes[i].velocity.y += 7 * dt
            motes[i].position += motes[i].velocity * dt
        }
        guard !still, beating > 0.5, motes.count < 28, Double(random.unit()) < dt * (calm ? 3.0 : 8.0) else { return }
        let color = simd_mix(pigments.second, pigments.sheen, SIMD3(repeating: random.unit() * 0.6))
        let off = SIMD2(Double(random.unit()) - 0.5, Double(random.unit()) - 0.5) * size * 1.1
        scatter(from: position + off, count: 1, spread: 9, color: color, life: 1.7)
    }

    private mutating func scatter(from origin: SIMD2<Double>, count: Int, spread: Double, color: SIMD3<Float>, life: Double) {
        for _ in 0..<count {
            let angle = Double(random.unit()) * 2 * .pi, speed = spread * (0.3 + 0.7 * Double(random.unit()))
            motes.append(Mote(position: origin, velocity: SIMD2(cos(angle), sin(angle) - 0.3) * speed + velocity * 0.25,
                              life: life * (0.6 + 0.6 * Double(random.unit())), size: 0.45 + 0.65 * Double(random.unit()),
                              twinkle: Double(random.unit()) * 20, color: color))
        }
    }

    static func ease(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * x * (x * (x * 6 - 15) + 10)
    }
}
