//
//  KeyRepeatHandPose.swift
//  rootshell
//
//  Poses the two hands on the Key Repeat keyboard. The palm is one solid with
//  its own frame; every finger is three bones on three joints, bent from its
//  knuckle to wherever its tip has to be the way a real finger bends. The
//  shader gets each bone as a frame to sculpt flesh around.
//

import Foundation

nonisolated enum KeyRepeatHandPose {
    /// Floats per hand; the offsets are repeated in KeyRepeatDesk.metal.
    /// 0 bounding sphere · 4 wrist, then the palm's across, back and along axes · 16 the forearm's three axes ·
    /// 25 four knuckles and the thumb's two joints in the palm's frame ·
    /// 43 five digits, index to pinky then thumb, of `digitStride`.
    static let stride = 218
    /// A bounding sphere, three bones of (origin, back, along, length), and how hard the pad is pressed.
    static let digitStride = 35

    /// Bone lengths from the knuckle out, in key units (a key is 19 mm). Index to pinky.
    private static let bones: [[Double]] = [[2.12, 1.22, 0.86], [2.24, 1.32, 0.9], [2.1, 1.26, 0.88], [1.72, 1.02, 0.8]]
    /// Half-depths at the fingertips, which sets how high a pad's middle sits over its key.
    private static let padDepth = [0.3, 0.31, 0.295, 0.26]
    private static let thumbDepth = 0.36
    /// The palm in its own frame, from the middle of the wrist: across toward the little finger,
    /// up out of the back of the hand, and along toward the fingers. Knuckles run index to pinky, along an arch.
    private static let knuckles = [KeyRepeatPoint(-1.42, 0.2, 4.5), KeyRepeatPoint(-0.42, 0.36, 4.72),
                                   KeyRepeatPoint(0.6, 0.24, 4.5), KeyRepeatPoint(1.5, -0.04, 4.08)]
    private static let thumbRoot = KeyRepeatPoint(-0.95, -0.35, 0.7)
    private static let thumbKnuckle = KeyRepeatPoint(-2.42, -0.72, 2.6)

    /// Three axes and where they meet.
    private struct Frame {
        var origin: KeyRepeatPoint
        var across: KeyRepeatPoint
        var back: KeyRepeatPoint
        var along: KeyRepeatPoint

        func world(_ p: KeyRepeatPoint) -> KeyRepeatPoint { origin + across * p.x + back * p.y + along * p.z }
    }

    private struct Bone {
        var origin: KeyRepeatPoint
        var back: KeyRepeatPoint
        var along: KeyRepeatPoint
        var length: Double
        var end: KeyRepeatPoint { origin + along * length }
    }

    static func data(left: KeyRepeatHand, right: KeyRepeatHand, travel: [Double], board: KeyRepeatBoard) -> [Float] {
        one(side: -1, hand: left, travel: travel, board: board) + one(side: 1, hand: right, travel: travel, board: board)
    }

    /// `side` is 1 for the right hand and -1 for the left, whose frames mirror it.
    private static func one(side: Double, hand: KeyRepeatHand, travel: [Double], board: KeyRepeatBoard) -> [Float] {
        guard hand.tips.count == 5 else { return Array(repeating: 0, count: stride) }
        let home = KeyRepeatPoint((side < 0 ? 3.75 : 9.75) + hand.dx, board.capTopY(z: 2.4, travel: 0) + hand.dy, 2.38 + hand.dz)

        /// The middle of a fingertip's pad over whatever it is on, and how far down that is.
        func pad(_ tip: KeyRepeatTip, depth: Double) -> (point: KeyRepeatPoint, press: Double) {
            let z = min(max(tip.z, 0), Double(KeyRepeatKeyboard.rows))
            let row = KeyRepeatKeyboard.rows - 1 - min(KeyRepeatKeyboard.rows - 1, Int(z))
            let under = KeyRepeatKeyboard.keys.firstIndex { $0.row == row && tip.x >= $0.x && tip.x < $0.x + $0.width }
            let down = under.map { travel[$0] } ?? 0
            // A pad gives a little as it bears down.
            let give = down * max(0, 1 - tip.lift * 8)
            return (KeyRepeatPoint(tip.x, board.capTopY(z: z, travel: down) + tip.lift + depth * (0.94 - 0.1 * give), tip.z), give)
        }

        // Forearms come in from the elbows, so the hands toe in; the palm rises to its knuckles and leans outward.
        let yaw = (side < 0 ? 0.23 : 0.17) - side * hand.dx * 0.022, pitch = 0.15 + hand.dy * 0.1, roll = 0.1
        let along = KeyRepeatPoint(-side * sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        let level = KeyRepeatPoint(side * cos(yaw), 0, sin(yaw))
        let up = (KeyRepeatPoint(0, 1, 0) - along * along.y).unit
        var palm = Frame(origin: home, across: level * cos(roll) - up * sin(roll), back: up * cos(roll) + level * sin(roll), along: along)
        let anchor = home + KeyRepeatPoint(side * -0.36, 0.86, -3.72)
        palm.origin = anchor - (palm.world(knuckles[1]) - palm.origin)

        // The forearm runs on back and out from the wrist, nearly level.
        let armAlong = KeyRepeatPoint(side < 0 ? -0.46 : 0.36, -0.05, -1).unit
        let armBack = (KeyRepeatPoint(side * 0.12, 1, 0) - armAlong * (side * 0.12 * armAlong.x + armAlong.y)).unit
        let armAcross = (palm.across - armAlong * palm.across.dot(armAlong) - armBack * palm.across.dot(armBack)).unit

        // A finger that would have to stretch past its length takes the palm with it.
        let targets = (0..<4).map { pad(hand.tips[$0 + 1], depth: padDepth[$0]) }
        for _ in 0..<2 {
            for finger in 0..<4 {
                let gap = targets[finger].point - palm.world(knuckles[finger])
                let short = gap.length - bones[finger].reduce(0, +) * 0.95
                if short > 0 { palm.origin = palm.origin + KeyRepeatPoint(gap.x, 0, gap.z).unit * short }
            }
        }

        var digits: [(bones: [Bone], press: Double)] = []
        for finger in 0..<4 {
            digits.append((bend(knuckle: palm.world(knuckles[finger]), pad: targets[finger].point, lengths: bones[finger]), targets[finger].press))
        }
        let target = pad(hand.tips[0], depth: thumbDepth)
        digits.append((thumb(palm: palm, side: side, pad: target.point), target.press))

        var out: [Float] = []
        out.reserveCapacity(stride)
        func put(_ p: KeyRepeatPoint) { out.append(contentsOf: [Float(p.x), Float(p.y), Float(p.z)]) }
        func sphere(_ points: [KeyRepeatPoint], margin: Double) {
            let middle = points.reduce(KeyRepeatPoint(0, 0, 0), +) * (1 / Double(points.count))
            put(middle)
            out.append(Float((points.map { ($0 - middle).length }.max() ?? 0) + margin))
        }
        sphere([palm.origin] + digits.flatMap { $0.bones.map(\.origin) + [$0.bones[2].end] }, margin: 1.1)
        put(palm.origin); put(palm.across); put(palm.back); put(palm.along)
        put(armAcross); put(armBack); put(armAlong)
        knuckles.forEach(put); put(thumbRoot); put(thumbKnuckle)
        for digit in digits {
            sphere(digit.bones.map(\.origin) + [digit.bones[2].end], margin: 0.62)
            for bone in digit.bones {
                put(bone.origin); put(bone.back); put(bone.along)
                out.append(Float(bone.length))
            }
            out.append(Float(digit.press))
        }
        return out
    }

    /// Bends a finger from knuckle to pad. The last joint bends a little over half as far as
    /// the middle one, as it does in a hand pressing with its pad, which leaves one answer.
    private static func bend(knuckle: KeyRepeatPoint, pad: KeyRepeatPoint, lengths: [Double]) -> [Bone] {
        let last = 0.45
        var forward = KeyRepeatPoint(pad.x - knuckle.x, 0, pad.z - knuckle.z)
        let across = max(forward.length, 0.001)
        forward = forward * (1 / across)
        let rise = pad.y - knuckle.y

        func reach(_ bend: Double) -> (x: Double, y: Double) {
            (lengths[0] + lengths[1] * cos(bend) + lengths[2] * cos(bend * (1 + last)),
             -(lengths[1] * sin(bend) + lengths[2] * sin(bend * (1 + last))))
        }
        let wanted = (across * across + rise * rise).squareRoot()
        var low = 0.05, high = 1.8
        for _ in 0..<22 {
            let mid = (low + high) / 2
            let end = reach(mid)
            if (end.x * end.x + end.y * end.y).squareRoot() > wanted { low = mid } else { high = mid }
        }
        let bend = (low + high) / 2
        let end = reach(bend)
        let first = atan2(rise, across) - atan2(end.y, end.x)

        var out: [Bone] = []
        var origin = knuckle
        for (angle, length) in zip([first, first - bend, first - bend * (1 + last)], lengths) {
            let bone = Bone(origin: origin, back: forward * -sin(angle) + KeyRepeatPoint(0, cos(angle), 0),
                            along: forward * cos(angle) + KeyRepeatPoint(0, sin(angle), 0), length: length)
            out.append(bone)
            origin = bone.end
        }
        return out
    }

    /// The thumb: a bone inside the palm, then two that reach in under it to the space bar on the side of its tip.
    private static func thumb(palm: Frame, side: Double, pad: KeyRepeatPoint) -> [Bone] {
        let first = 1.66, second = 1.24
        let root = palm.world(thumbRoot), knuckle = palm.world(thumbKnuckle)
        var reach = pad - knuckle
        let longest = (first + second) * 0.985
        if reach.length > longest { reach = reach * (longest / reach.length) }
        let distance = reach.length
        let e = reach.unit
        // It bows outward, away from the fingers and up.
        let out = KeyRepeatPoint(-side * 0.8, 0.55, 0)
        let n = (out - e * out.dot(e)).unit
        let cosine = min(1, max(-1, (first * first + distance * distance - second * second) / (2 * first * distance)))
        let joint = knuckle + e * (first * cosine) + n * (first * (1 - cosine * cosine).squareRoot())
        // Its nail faces up and toward the other hand.
        let facing = KeyRepeatPoint(-side * 0.5, 0.86, -0.1)
        func bone(_ a: KeyRepeatPoint, _ b: KeyRepeatPoint) -> Bone {
            let along = (b - a).unit
            return Bone(origin: a, back: (facing - along * facing.dot(along)).unit, along: along, length: (b - a).length)
        }
        return [bone(root, knuckle), bone(knuckle, joint), bone(joint, knuckle + reach)]
    }
}
