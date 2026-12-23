// JellyfishAnatomy.swift
// rootshell

import Foundation

/// The animals that visit. Raw values select a skin in JellyfishSkin.metal.
public nonisolated enum JellyfishSpecies: Int32, CaseIterable, Sendable {
    case seaNettle, moonJelly, crystalJelly, crownJelly, flowerHat
}

/// Shape and habits of one species. Lengths are in bell radii.
nonisolated struct JellyfishAnatomy: Sendable {
    // Bell: how far the wall turns from the apex to the margin, and how early.
    var sweep: Float = 1.6
    var curve: Float = 1
    var groove: Float = 0
    var thickness: Float = 0.2
    /// Radians the margin folds in at full contraction, and how late it follows.
    var squeeze: Float = 0.7
    var lag: Float = 0.09
    var lappets: Float = 16
    var lappetDepth: Float = 0.05
    var relief: Float = 0.5
    var gloss: Float = 1
    var gelDensity: Float = 0.1
    var pigmentDensity: Float = 0.5
    var lightDepth: Float = -0.15
    var organLight: Float = 0.5
    var restingSpark: Float = 0.3

    var tentacles = 0
    var tentacleNodes = 16
    var tentacleLength: Float = 4
    var tentacleWidth: Float = 0.012
    var coil: Float = 0
    var coils: Float = 8
    /// How much of the pigment the tentacles carry.
    var stain: Float = 0.4
    var tipLight: Float = 0
    var beads: Float = 0
    /// How firmly a strand holds the wall's direction near its root.
    var stiffness: Float = 3

    var arms = 0
    var armNodes = 12
    var armLength: Float = 3
    var armWidth: Float = 0.2
    var armRoot: Float = 0.12
    var frill: Float = 0.5

    /// Hairs, length, half width, brightness.
    var fringe = SIMD4<Float>.zero

    var size: Float = 1
    var pulse: ClosedRange<Float> = 2.6...3.6
    var thrust: Float = 1
    /// Resting tilt of the apex toward the viewer, radians.
    var pitch: Float = 0
    var flashes = 0...2
}

extension JellyfishSpecies {
    nonisolated var anatomy: JellyfishAnatomy {
        var a = JellyfishAnatomy()
        switch self {
        case .seaNettle:
            a.sweep = 1.72; a.curve = 0.92; a.thickness = 0.17
            a.squeeze = 0.40; a.lappets = 32; a.lappetDepth = 0.035; a.relief = 0.45
            a.gelDensity = 0.085; a.pigmentDensity = 0.80
            a.tentacles = 24; a.tentacleNodes = 20; a.tentacleLength = 5.6; a.tentacleWidth = 0.0095
            a.coil = 0.014; a.beads = 90; a.stain = 0.72
            a.arms = 4; a.armNodes = 16; a.armLength = 4.4; a.armWidth = 0.42; a.frill = 0.60
            a.pitch = -0.16
        case .moonJelly:
            a.sweep = 1.52; a.curve = 1.45; a.thickness = 0.20
            a.squeeze = 0.66; a.lappets = 8; a.lappetDepth = 0.035; a.relief = 0.22
            a.gelDensity = 0.10; a.pigmentDensity = 0.34; a.organLight = 0.62
            a.arms = 4; a.armNodes = 8; a.armLength = 1.35; a.armWidth = 0.17; a.armRoot = 0.10; a.frill = 0.5
            a.fringe = SIMD4(190, 0.36, 0.0065, 0.75)
            a.size = 1.12; a.pulse = 2.4...3.2; a.thrust = 0.8; a.pitch = 0.52
        case .crystalJelly:
            a.sweep = 1.50; a.curve = 0.98; a.thickness = 0.34; a.lightDepth = -0.05
            a.squeeze = 0.40; a.lappets = 36; a.lappetDepth = 0.008; a.relief = 0.3; a.gloss = 1.3
            a.gelDensity = 0.055; a.pigmentDensity = 0; a.organLight = 0.22; a.restingSpark = 1.5
            a.tentacles = 30; a.tentacleNodes = 14; a.tentacleLength = 3.6; a.tentacleWidth = 0.0055; a.coil = 0.008
            a.pulse = 2.0...2.8; a.thrust = 0.8; a.pitch = 0.20; a.flashes = 1...3
        case .crownJelly:
            a.sweep = 1.62; a.curve = 0.50; a.groove = 0.055; a.thickness = 0.16
            a.squeeze = 0.52; a.lappets = 24; a.lappetDepth = 0.10; a.relief = 1.0; a.gloss = 1.1
            a.gelDensity = 0.10; a.pigmentDensity = 1.1; a.organLight = 0.5; a.restingSpark = 0.55
            a.tentacles = 12; a.tentacleNodes = 14; a.tentacleLength = 2.9; a.tentacleWidth = 0.020; a.stiffness = 6; a.stain = 0.6
            a.size = 0.88; a.pulse = 2.4...3.4; a.thrust = 1.1; a.pitch = -0.10; a.flashes = 2...4
        case .flowerHat:
            a.sweep = 1.66; a.curve = 1.12; a.thickness = 0.20
            a.squeeze = 0.60; a.lappets = 0; a.lappetDepth = 0; a.relief = 0.8
            a.gelDensity = 0.07; a.pigmentDensity = 0.95; a.organLight = 0.6; a.restingSpark = 1.3
            a.tentacles = 28; a.tentacleNodes = 10; a.tentacleLength = 1.7; a.tentacleWidth = 0.011; a.coil = 0.022; a.coils = 3.5; a.tipLight = 1
            a.arms = 4; a.armNodes = 6; a.armLength = 0.62; a.armWidth = 0.13; a.armRoot = 0.05; a.frill = 0.7
            a.fringe = SIMD4(84, 0.30, 0.012, 0.9)
            a.size = 0.94; a.pitch = 0.16; a.flashes = 1...2
        }
        return a
    }
}
