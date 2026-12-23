// ButterflyFlock.swift
// rootshell

import Foundation
import simd

/// Everyone on screen during a visit, and the flower they came for.
final class ButterflyFlock {
    /// What a visit needs to know about its surroundings, each frame.
    struct Conditions {
        /// The view, in points.
        var size = CGSize.zero
        /// The part of its height not under the keyboard.
        var floor = 0.0
        var field: TextAvoidanceField?
        var calm = true
        var still = false
        /// Skips the dance, which keeps two butterflies at full rate.
        var economical = false
    }

    struct Guest {
        var species: ButterflySpecies
        var pigments: ButterflyPigments
    }

    struct Invitation {
        var guests: [Guest]
        var speed = 1.0
        /// Petal colours of a flower to land on, or nil for none.
        var flower: (kind: ButterflyFlower.Kind, petal: SIMD3<Float>, tip: SIMD3<Float>)?
        /// Seconds between one arrival and the next, at most.
        var spread = 4.0
    }

    /// The most at once, however often Visit Now is tapped.
    static let limit = 8

    private(set) var visitors: [ButterflyVisitor] = []
    private(set) var flower: ButterflyFlower?
    private var flowerWait = 0.0
    private var flowerLinger = 0.0
    private var flowerCheck = 0.0
    private var dances: [Dance] = []
    private var danceRest = 0.0
    private var nextID = 0
    private var random: SplitMix

    private struct Dance {
        var a: Int, b: Int
        var time = 0.0
        var length: Double
        var angle: Double
        var spin: Double
        var radius: Double
        /// The ring they draw in to, from wherever they met.
        var closeRadius: Double
        /// How far the pair have given themselves to it, and how fast that is changing.
        var weight = 0.0
        var warming = 0.0
    }

    init(seed: UInt64 = .random(in: 0 ... .max)) { random = SplitMix(seed: seed) }

    var isEmpty: Bool { visitors.isEmpty && flower == nil }
    /// Something is moving fast enough to need every frame.
    var isLively: Bool { visitors.contains { $0.isBeating && $0.isAbroad } }

    /// Forewing length for a view this size.
    static func size(in view: CGSize) -> Double {
        min(max((Double(view.width) * Double(view.height)).squareRoot() * 0.082, 21), 58)
    }

    func clear() {
        visitors = []
        flower = nil
        dances = []
    }

    // MARK: Arrivals

    func invite(_ invitation: Invitation, _ conditions: Conditions) {
        let width = Double(conditions.size.width), floor = conditions.floor
        let guests = invitation.guests.prefix(max(Self.limit - visitors.count, 0))
        guard width > 40, floor > 40, !guests.isEmpty else { return }
        let base = Self.size(in: CGSize(width: width, height: floor))
        let fromLeft = random.unit() < 0.5
        // The group comes in at the clearest of a few heights.
        let entryY = (0..<6).map { _ in 0.18 + 0.40 * unit() }.min {
            func text(_ y: Double) -> Double {
                let edge = fromLeft ? 0 : width
                return ButterflyRoute.clutter(from: SIMD2(edge, y * floor), to: SIMD2(edge + (fromLeft ? 0.4 : -0.4) * width, y * floor), field: conditions.field)
            }
            return text($0) < text($1)
        } ?? 0.35
        if flower == nil, let bloom = invitation.flower { flower = plant(bloom, base: base, conditions) }
        let lands = flower != nil && !visitors.contains { $0.arrival != nil || $0.grip > 0 } && flower?.isLeaving == false

        var wait = 0.0
        for (i, guest) in guests.enumerated() {
            let size = base * guest.species.scale * (0.90 + 0.20 * unit())
            let cruise = base * (0.62 + 0.22 * unit()) * min(max(invitation.speed, 0.25), 2) * (conditions.calm ? 1.15 : 1.45)
            var seat: SIMD2<Double>?
            if i == 0, lands, let flower {
                // Aim at the bloom as it will stand once open.
                let out = flower.face.act(SIMD3(0, 0, 1))
                let bloom = SIMD2(flower.x * width + flower.lean, floor - flower.height)
                seat = (bloom + SIMD2(Double(out.x), -Double(out.y)) * (flower.dome * flower.radius + 0.15 * size)) / SIMD2(width, floor)
            }
            let route = ButterflyRoute(.init(size: CGSize(width: width, height: floor), fromLeft: fromLeft,
                                             entryY: min(max(entryY + 0.22 * (unit() - 0.5), 0.10), 0.72),
                                             seat: seat, reach: size, field: conditions.field), using: &random)
            let rest = 9 + 6 * unit()
            var visitor = ButterflyVisitor(id: nextID, species: guest.species, pigments: guest.pigments, size: size, route: route,
                                           wait: wait, restTime: rest, cruise: cruise, fromLeft: fromLeft,
                                           calm: conditions.calm, still: conditions.still, seed: random.next())
            nextID += 1
            if seat != nil, let arrival = visitor.arrival {
                // The bloom should be open before its guest arrives.
                let ready = ButterflyFlower.growTime + 1.2
                if arrival < ready { visitor.delay(ready - arrival) }
                flowerWait = max(0, arrival - ready - 1.5)
                flowerLinger = 5
            }
            visitors.append(visitor)
            wait += 0.6 + max(invitation.spread - 0.6, 0) * unit()
        }
    }

    private func unit() -> Double { Double(random.unit()) }

    /// Picks a spot with no text around it, or none at all.
    private func plant(_ bloom: (kind: ButterflyFlower.Kind, petal: SIMD3<Float>, tip: SIMD3<Float>), base: Double, _ conditions: Conditions) -> ButterflyFlower? {
        let width = Double(conditions.size.width), floor = conditions.floor
        let radius = base * (bloom.kind == .cosmos ? 0.98 : (bloom.kind == .aster ? 0.84 : 0.92))
        var best: (x: Double, height: Double, score: Double)?
        for _ in 0..<16 {
            let height = min(max(floor * (0.30 + 0.20 * unit()), base * 2.3), min(330, floor * 0.62))
            let x = 0.12 + 0.76 * unit()
            var score = 0.10 * unit()
            if let field = conditions.field {
                let foot = SIMD2(x * width, floor)
                for (up, reach) in [(1.0, radius * 1.5), (0.7, radius * 0.6), (0.35, radius * 0.6), (0.08, radius * 0.6)] {
                    score += ButterflyRoute.clutter(at: foot - SIMD2(0, height * up), radius: reach, field: field) * (up == 1 ? 2 : 1)
                }
            }
            if score < best?.score ?? .infinity { best = (x, height, score) }
        }
        guard let best, best.score < 0.55 else { return nil }
        let lean = (best.x < 0.5 ? 1.0 : -1.0) * best.height * (0.05 + 0.11 * unit())
        return ButterflyFlower(kind: bloom.kind, seed: unit() * 50, x: best.x, height: best.height, radius: radius, lean: lean,
                               petal: bloom.petal, petalTip: bloom.tip)
    }

    /// Applies a settings change to butterflies already in the air.
    func restyle(calm: Bool, still: Bool) {
        for i in visitors.indices { visitors[i].calm = calm; visitors[i].still = still }
    }

    /// Gives everyone here new colours.
    func recast(_ guests: [Guest]) {
        for (i, guest) in zip(visitors.indices, guests) { visitors[i].recolor(guest.species, guest.pigments) }
    }

    // MARK: Each frame

    func advance(_ elapsed: Double, _ conditions: Conditions) {
        let dt = min(max(elapsed, 0), 0.1)
        let width = Double(conditions.size.width), floor = conditions.floor
        guard !isEmpty, width > 1, floor > 1 else { return }
        tend(dt, conditions)
        for i in visitors.indices { visitors[i].advance(dt, width: width, floor: floor, flower: flower) }
        steer(dt, conditions)
        let danced = dance(dt, conditions)
        for i in visitors.indices {
            let turn = danced[visitors[i].id]
            let place = turn?.place ?? visitors[i].way
            visitors[i].settle(at: place + visitors[i].push, dt, flower: flower, depth: turn?.depth ?? 1)
            if visitors[i].touchdown { flower?.bear(1); flower?.push(SIMD2(0, visitors[i].size * 1.5)) }
            if visitors[i].liftoff { flower?.bear(0); flower?.push(SIMD2(0, -visitors[i].size * 1.6)) }
        }
        visitors.removeAll { $0.isGone }
    }

    private func tend(_ dt: Double, _ conditions: Conditions) {
        guard flower != nil else { return }
        if flowerWait > 0 { flowerWait -= dt; return }
        flower?.advance(dt, breeze: conditions.still ? 0.15 : 1)
        let wanted = visitors.contains { $0.arrival != nil || $0.grip > 0 }
        if !wanted {
            flowerLinger -= dt
            if flowerLinger <= 0 { flower?.leave() }
        }
        // New output over the bloom: its guest starts up, and it goes back down.
        flowerCheck -= dt
        if flowerCheck <= 0, let field = conditions.field, let standing = flower, !standing.isLeaving {
            flowerCheck = 0.5
            let bloom = standing.stem(width: Double(conditions.size.width), floor: conditions.floor).bloom
            if ButterflyRoute.clutter(at: bloom, radius: standing.radius, field: field) > 0.8 {
                for i in visitors.indices where visitors[i].isResting { visitors[i].startle() }
                if !visitors.contains(where: { $0.grip > 0 }) { flower?.leave() }
            }
        }
        if flower?.isGone == true { flower = nil }
    }

    /// Eases butterflies off text, the cursor and one another.
    private func steer(_ dt: Double, _ conditions: Conditions) {
        let smallest = min(Double(conditions.size.width), conditions.floor), cramp = min(1, smallest / 400)
        let field = conditions.field.flatMap { $0.isActive ? $0 : nil }
        let limit = field != nil ? min(110, smallest * 0.28) : min(70, smallest * 0.18)
        for i in visitors.indices where visitors[i].isAbroad {
            var force = SIMD2<Double>.zero
            let me = visitors[i]
            if !conditions.still {
                for other in visitors where other.id != me.id && other.isAbroad && !partners(me.id, other.id) {
                    let reach = 1.7 * (me.size + other.size) * cramp
                    var apart = me.way + me.push - other.way - other.push
                    let distance = simd_length(apart)
                    guard distance < reach else { continue }
                    if distance < 0.5 { apart = SIMD2(cos(me.seed), sin(me.seed)) } else { apart /= distance }
                    let near = 1 - distance / reach
                    force += apart * 700 * near * near
                    visitors[i].alarm = max(visitors[i].alarm, 0.35 * near)
                }
            }
            if let field {
                let sample = TextAvoidanceForce.evaluate(at: CGPoint(x: me.lane.x, y: me.lane.y), field: field, bandRadius: 60,
                                                         cursorInfluenceScale: 2, seed: me.id)
                // Text on every side would only shake it; then just mind the cursor.
                if field.coverage <= CoverageGate.suppress { force += SIMD2(sample.bandFx, sample.bandFy) * 300 }
                force += SIMD2(sample.cursorFx, sample.cursorFy) * 600
                if sample.agitation > 0.35 {
                    if me.isResting { visitors[i].startle() } else { visitors[i].alarm = max(me.alarm, sample.agitation * 0.8) }
                }
            }
            visitors[i].yield(to: conditions.still ? force * 0.5 : force * (1 - me.grip), dt, limit: limit)
        }
    }

    // MARK: The dance

    private func partners(_ a: Int, _ b: Int) -> Bool { dances.contains { ($0.a == a && $0.b == b) || ($0.a == b && $0.b == a) } }

    /// Two butterflies that meet in the open spiral round each other for a few seconds.
    private func dance(_ dt: Double, _ conditions: Conditions) -> [Int: (place: SIMD2<Double>, depth: Double)] {
        danceRest -= dt
        if danceRest <= 0, dances.isEmpty, !conditions.still, !conditions.economical {
            for (i, a) in visitors.enumerated() where a.isFree {
                for b in visitors[(i + 1)...] where b.isFree && dances.isEmpty {
                    let apart = a.way + a.push - b.way - b.push
                    guard simd_length(apart) < 3.4 * (a.size + b.size) / 2 else { continue }
                    let ring = SIMD2(apart.x, apart.y / 0.62)
                    dances.append(Dance(a: a.id, b: b.id, length: 5 + 3 * unit(), angle: atan2(ring.y, ring.x),
                                        spin: (unit() < 0.5 ? -1 : 1) * (conditions.calm ? 1.25 : 2.3),
                                        radius: simd_length(ring) / 2, closeRadius: 0.52 * (a.size + b.size)))
                    danceRest = 14
                }
            }
        }
        var places: [Int: (SIMD2<Double>, Double)] = [:]
        for i in dances.indices.reversed() {
            var d = dances[i]
            guard let a = visitors.first(where: { $0.id == d.a }), let b = visitors.first(where: { $0.id == d.b }) else {
                dances.remove(at: i); continue
            }
            d.time += dt
            let on = d.time < d.length && a.isFree && b.isFree && !conditions.still
            // Eased by speed as well, so one broken off early still parts gently.
            let steps = max(Int((dt / 0.02).rounded(.up)), 1), h = dt / Double(steps)
            for _ in 0..<steps {
                let pull = on ? 3.0 : 2.0
                d.warming += (((on ? 1 : 0) - d.weight) * pull * pull - d.warming * 2 * pull) * h
                d.weight += d.warming * h
            }
            if !on, d.weight < 0.002 { dances.remove(at: i); continue }
            d.angle += d.spin * dt * d.weight
            d.radius += (d.closeRadius - d.radius) * (1 - exp(-dt / 1.1))
            let w = d.weight
            let middle = (a.way + b.way) / 2 - SIMD2(0, d.radius * 0.5 * w)
            let offset = SIMD2(cos(d.angle), sin(d.angle) * 0.62) * d.radius
            places[d.a] = (a.way + (middle + offset - a.way) * w, 1 + 0.10 * sin(d.angle) * w)
            places[d.b] = (b.way + (middle - offset - b.way) * w, 1 - 0.10 * sin(d.angle) * w)
            dances[i] = d
        }
        return places
    }
}
