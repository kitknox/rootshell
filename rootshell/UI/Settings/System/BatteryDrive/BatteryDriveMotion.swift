//
//  BatteryDriveMotion.swift
//  rootshell
//
//  What happens on the Battery preview's road between one setting and the
//  next. A new cap sends a truck past, and the car behind it is another one
//  when it has gone by. Everything else eases to where it belongs. Asked once
//  per frame, so an interruption just changes where things are heading.
//

import Foundation

nonisolated final class BatteryDriveMotion {
    /// What the settings call for.
    struct Scene: Hashable, Sendable {
        var car: BatteryDriveCar
        /// Adaptive only: the car that takes over when the power source changes.
        var alternate: BatteryDriveCar?
        /// The battery saver is holding redraws to 30 Hz, whatever the car.
        var isPaced = false
        var isPlugged = true

        fileprivate var partner: (car: BatteryDriveCar, paces: Bool)? {
            isPaced ? (.eco, true) : alternate.map { ($0, false) }
        }
        fileprivate var speed: Double { isPaced ? BatteryDriveCar.eco.speed : car.speed }
    }

    /// How long the truck takes to cross the card.
    private static let passing = 1.35
    private static let truckLength = 12.1
    /// The truck's nose when its side covers the car from end to end.
    private static let covering = 7.9

    private var target: Scene
    private var car: BatteryDriveCar
    private var partner: BatteryDriveFrame.Partner?
    private var lastTime: Double?
    /// Starts where each world has its landmark in view.
    private var distance = 24.0
    private var speed: Double
    private var plugged: Double
    private var paced: Double
    private var passStart: Double?
    private var hasSwapped = false
    private var flashStart: Double?
    /// The last frame shown, to hold on while the app is inactive.
    private(set) var latest: BatteryDriveFrame?

    init(_ scene: Scene) {
        target = scene
        car = scene.car
        speed = scene.speed
        plugged = scene.isPlugged ? 1 : 0
        paced = scene.isPaced ? 1 : 0
        partner = Self.parked(scene)
    }

    func select(_ scene: Scene) { target = scene }

    func flashHeadlights(at time: Double) { flashStart = time }

    /// The scene at `time`, for a card `aspect` times as wide as it is tall.
    func frame(at time: Double, aspect: Double, exposure: Double, isStill: Bool) -> BatteryDriveFrame {
        // Long gaps, like a trip to the background, don't fling the car down the road.
        let step = isStill ? 0 : lastTime.map { min(max(time - $0, 0), 0.1) } ?? 0
        lastTime = time
        advance(step, time: time)

        var frame = BatteryDriveFrame()
        frame.time = isStill ? 3.4 : time
        frame.distance = distance
        frame.speed = speed
        frame.exposure = exposure
        frame.car = car
        frame.partner = partner
        frame.plugged = plugged
        frame.zoom = 1 + 0.42 * paced
        frame.shift = 1.75 * paced
        frame.isStill = isStill
        frame.truck = isStill ? nil : truck(at: time, aspect: aspect, shift: frame.shift, zoom: frame.zoom)
        if let flashStart {
            let age = time - flashStart
            // Two quick flashes.
            if age < 0.6 { frame.flash = max(0, sin(age / 0.6 * 2 * .pi * 2 - .pi / 2) * 0.5 + 0.5) } else { self.flashStart = nil }
        }
        latest = frame
        return frame
    }

    // MARK: Steps

    private func advance(_ step: Double, time: Double) {
        distance += speed * step
        func ease(_ value: inout Double, to goal: Double, over constant: Double) { value += (goal - value) * (1 - exp(-step / constant)) }
        ease(&speed, to: passStart != nil && !hasSwapped ? speed : target.speed, over: 0.5)
        ease(&plugged, to: target.isPlugged ? 1 : 0, over: 0.3)
        ease(&paced, to: target.isPaced ? 1 : 0, over: 0.55)
        if passStart == nil, target.car != car {
            passStart = time
            hasSwapped = false
        }
        movePartner(step)
    }

    private func truck(at time: Double, aspect: Double, shift: Double, zoom: Double) -> Double? {
        guard let passStart else { return nil }
        // The card's edges, out where the truck's near side runs.
        let middle = 0.87 + shift, reach = 1.65 * aspect * zoom
        let start = middle - reach, end = middle + reach + Self.truckLength
        let nose = start + (end - start) * (time - passStart) / Self.passing
        if !hasSwapped, nose >= Self.covering + shift {
            // Out of sight behind it. The latest choice wins, however many were made on the way.
            hasSwapped = true
            car = target.car
            speed = target.speed
            partner = Self.parked(target)
        }
        guard nose < end else {
            self.passStart = nil
            return nil
        }
        return nose
    }

    // MARK: The other car

    /// Behind in the far lane, or out in front with the light bar on.
    private static func slot(paces: Bool) -> (x: Double, z: Double, away: Double) {
        paces ? (4.3, 0, 15) : (-2.55, -2.95, -13)
    }

    private static func parked(_ scene: Scene) -> BatteryDriveFrame.Partner? {
        scene.partner.map { .init(car: $0.car, x: slot(paces: $0.paces).x, z: slot(paces: $0.paces).z, paces: $0.paces) }
    }

    private func movePartner(_ step: Double) {
        let wanted = target.partner
        if var current = partner {
            let slot = Self.slot(paces: current.paces)
            if let wanted, wanted.car == current.car, wanted.paces == current.paces {
                current.x += (slot.x - current.x) * (1 - exp(-step / 0.45))
                partner = current
            } else {
                // Falls back, or pulls away, until it's off the card.
                current.x += (slot.away > 0 ? 1 : -1) * (3 + 1.4 * abs(current.x - slot.x)) * step
                partner = abs(current.x) >= abs(slot.away) ? nil : current
            }
        } else if let wanted, passStart == nil || hasSwapped {
            let slot = Self.slot(paces: wanted.paces)
            partner = .init(car: wanted.car, x: slot.away, z: slot.z, paces: wanted.paces)
        }
    }
}
