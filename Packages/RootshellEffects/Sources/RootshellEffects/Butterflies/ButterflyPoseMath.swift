// ButterflyPoseMath.swift
// rootshell

import Foundation
import simd

nonisolated enum ButterflyPoseMath {
    /// The body's rotation into view space. Yaw 0 flies to the right and grows
    /// toward the far side; the viewer looks down on the flight by `tilt`.
    static func turn(yaw: Double, pitch: Double, roll: Double, tilt: Double) -> simd_quatf {
        let heading = SIMD3(cos(yaw), 0, -sin(yaw)), sky = SIMD3(0.0, 1, 0)
        let forward = heading * cos(pitch) + sky * sin(pitch), lift = sky * cos(pitch) - heading * sin(pitch)
        let right = simd_cross(forward, lift)
        let up = lift * cos(roll) + right * sin(roll), side = right * cos(roll) - lift * sin(roll)
        func view(_ v: SIMD3<Double>) -> SIMD3<Float> {
            SIMD3<Float>(Float(v.x), Float(v.y * cos(tilt) - v.z * sin(tilt)), Float(v.y * sin(tilt) + v.z * cos(tilt)))
        }
        return simd_quatf(simd_float3x3(view(side), view(forward), view(up)))
    }

    /// The yaw that would point a body the way this one points.
    static func yaw(of turn: simd_quatf, tilt: Double) -> Double {
        let ahead = turn.act(SIMD3(0, 1, 0))
        let depth = Double(ahead.z) * cos(tilt) - Double(ahead.y) * sin(tilt)
        return atan2(-depth, Double(ahead.x))
    }
}
