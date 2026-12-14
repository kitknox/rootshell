//
//  KeyRepeatHandPose.swift
//  rootshell
//
//  Poses the two hands on the Key Repeat keyboard. Every finger is three
//  bones on three joints, bent from its knuckle to wherever its tip has to
//  be the way a real finger bends, and handed to the shader as joints.
//

import Foundation

nonisolated enum KeyRepeatHandPose {
    /// Floats per hand: a bounding sphere, wrist and forearm, the thumb's four
    /// joints, four fingers of four joints, and which way each fingertip's back faces.
    static let stride = 82

    /// Bone lengths from the knuckle out, in key units (a key is 19 mm). Index to pinky.
    private static let bones: [[Double]] = [[2.1, 1.24, 0.94], [2.3, 1.4, 1.0], [2.15, 1.3, 0.96], [1.7, 0.98, 0.84]]
    /// Half-widths at the fingertips, which sets how high a pad's middle sits over its key.
    private static let tipRadius = [0.265, 0.275, 0.255, 0.23]
    /// The right hand's knuckles from the middle of its home keys, index to pinky: low and well
    /// back, so the fingers lie long over the keys, the middle one highest, and a little outward, so
    /// the fingers toe in toward the keys as they do from forearms that come in at an angle. The left mirrors them.
    private static let knuckles: [(x: Double, y: Double, z: Double)] = [
        (-1.3, 0.72, -3.85), (-0.16, 0.86, -4.2), (0.98, 0.76, -4.0), (2.02, 0.56, -3.05),
    ]

    static func data(left: KeyRepeatHand, right: KeyRepeatHand, travel: [Double], board: KeyRepeatBoard) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(stride * 2)
        for (isLeft, hand) in [(true, left), (false, right)] {
            out.append(contentsOf: one(isLeft: isLeft, hand: hand, travel: travel, board: board))
        }
        return out
    }

    private static func one(isLeft: Bool, hand: KeyRepeatHand, travel: [Double], board: KeyRepeatBoard) -> [Float] {
        guard hand.tips.count == 5 else { return Array(repeating: 0, count: stride) }
        let side = isLeft ? -1.0 : 1.0
        let origin = KeyRepeatPoint((isLeft ? 3.75 : 9.75) + hand.dx, board.capTopY(z: 2.4, travel: 0) + hand.dy, 2.38 + hand.dz)

        func pad(_ tip: KeyRepeatTip, radius: Double) -> KeyRepeatPoint {
            let z = min(max(tip.z, 0), Double(KeyRepeatKeyboard.rows))
            let row = KeyRepeatKeyboard.rows - 1 - min(KeyRepeatKeyboard.rows - 1, Int(z))
            let under = KeyRepeatKeyboard.keys.firstIndex { $0.row == row && tip.x >= $0.x && tip.x < $0.x + $0.width }
            let down = under.map { travel[$0] } ?? 0
            return KeyRepeatPoint(tip.x, board.capTopY(z: z, travel: down) + tip.lift + radius * 0.92, tip.z)
        }

        var joints: [[KeyRepeatPoint]] = []
        var backs: [KeyRepeatPoint] = []
        for finger in 0..<4 {
            let offset = knuckles[finger]
            let knuckle = KeyRepeatPoint(origin.x + side * offset.x, origin.y + offset.y, origin.z + offset.z)
            let pose = bend(knuckle: knuckle, pad: pad(hand.tips[finger + 1], radius: tipRadius[finger]), bones: bones[finger])
            joints.append(pose.joints)
            backs.append(pose.back)
        }
        let across = (joints[0][0] + joints[1][0] + joints[2][0] + joints[3][0]) * 0.25
        let wrist = across + KeyRepeatPoint(side * 0.42, -0.62, -4.3)
        let forearm = wrist + KeyRepeatPoint(side * 0.42, -0.1, -1).unit * 6

        // The thumb: a bone inside the hand, then two that reach in under it to the space bar.
        let base = wrist + KeyRepeatPoint(-side * 1.35, -0.45, 0.55)
        let root = wrist + KeyRepeatPoint(-side * 3.0, -0.42, 2.55)
        let thumb = twoBone(root: root, tip: pad(hand.tips[0], radius: 0.36), first: 1.7, second: 1.45,
                            out: KeyRepeatPoint(-side * 0.7, 0.7, -0.1))

        var out: [Float] = []
        func put(_ p: KeyRepeatPoint) { out.append(contentsOf: [Float(p.x), Float(p.y), Float(p.z)]) }
        // A sphere around the hand itself: fingertips to wrist, thumb and little finger either side.
        put(joints[1][3].mix(wrist, 0.5))
        out.append(Float((joints[1][3] - wrist).length * 0.5 + 2.4))
        put(wrist)
        put(forearm)
        put(base); put(root); put(thumb.joint); put(thumb.end)
        for finger in joints { finger.forEach(put) }
        backs.forEach(put)
        return out
    }

    /// Bends a finger from knuckle to pad. The last joint bends half as far as
    /// the middle one, as it does in a hand pressing with its pad, which leaves one answer.
    private static func bend(knuckle: KeyRepeatPoint, pad: KeyRepeatPoint, bones: [Double]) -> (joints: [KeyRepeatPoint], back: KeyRepeatPoint) {
        let lp = bones[0], lm = bones[1], ld = bones[2]
        var forward = KeyRepeatPoint(pad.x - knuckle.x, 0, pad.z - knuckle.z)
        let across = max(forward.length, 0.001)
        forward = forward * (1 / across)
        let rise = pad.y - knuckle.y

        func reach(_ bend: Double) -> (x: Double, y: Double) {
            let last = bend * 0.5
            return (lp + lm * cos(bend) + ld * cos(bend + last), -(lm * sin(bend) + ld * sin(bend + last)))
        }
        let wanted = (across * across + rise * rise).squareRoot()
        var low = 0.03, high = 1.95
        for _ in 0..<22 {
            let mid = (low + high) / 2
            let end = reach(mid)
            if (end.x * end.x + end.y * end.y).squareRoot() > wanted { low = mid } else { high = mid }
        }
        let bend = (low + high) / 2
        let end = reach(bend)
        let first = atan2(rise, across) - atan2(end.y, end.x)
        let angles = [first, first - bend, first - bend - bend * 0.5]

        var joints = [knuckle]
        for (index, angle) in angles.enumerated() {
            joints.append(joints[index] + (forward * cos(angle) + KeyRepeatPoint(0, sin(angle), 0)) * bones[index])
        }
        let last = angles[2]
        return (joints, forward * -sin(last) + KeyRepeatPoint(0, cos(last), 0))
    }

    private static func twoBone(root: KeyRepeatPoint, tip: KeyRepeatPoint, first: Double, second: Double,
                                out: KeyRepeatPoint) -> (joint: KeyRepeatPoint, end: KeyRepeatPoint) {
        var reach = tip - root
        var distance = reach.length
        let longest = (first + second) * 0.99
        if distance > longest { reach = reach * (longest / distance); distance = longest }
        let e = reach.unit
        let n = (out - e * out.dot(e)).unit
        let cosine = min(1, max(-1, (first * first + distance * distance - second * second) / (2 * first * distance)))
        return (root + e * (first * cosine) + n * (first * (1 - cosine * cosine).squareRoot()), root + reach)
    }
}
