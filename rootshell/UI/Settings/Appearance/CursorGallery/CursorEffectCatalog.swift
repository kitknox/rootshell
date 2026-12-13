//
//  CursorEffectCatalog.swift
//  rootshell
//
//  How the cursor effect gallery groups, times and colors each effect.
//

import SwiftUI

enum CursorEffectFamily: CaseIterable, Identifiable {
    case ribbons, spectrum, elements

    var id: Self { self }

    var title: String {
        switch self {
        case .ribbons: String(localized: "Ribbons", comment: "Cursor effect gallery family: trails in the cursor color")
        case .spectrum: String(localized: "Spectrum", comment: "Cursor effect gallery family: multicolored trails")
        case .elements: String(localized: "Elements", comment: "Cursor effect gallery family: fire, ice and lightning")
        }
    }

    var caption: String {
        switch self {
        case .ribbons: String(localized: "Trails and glows drawn in your cursor color.", comment: "Cursor effect gallery family caption")
        case .spectrum: String(localized: "Shifting color, from gradients to neon.", comment: "Cursor effect gallery family caption")
        case .elements: String(localized: "Fire, ice and lightning.", comment: "Cursor effect gallery family caption")
        }
    }

    var symbol: String {
        switch self {
        case .ribbons: "scribble.variable"
        case .spectrum: "rainbow"
        case .elements: "bolt.fill"
        }
    }

    var effects: [CursorEffect] {
        switch self {
        case .ribbons: [.warp, .sweep, .tail, .silk, .blazeTapered, .blazeNoTrail]
        case .spectrum: [.gradient, .rainbow, .neon, .aurora]
        case .elements: [.blaze, .frozen, .teslaCoil]
        }
    }
}

extension CursorEffect {
    /// The case `cursorTrail` in CursorTrails.metal switches on.
    var shaderIndex: Float {
        switch self {
        case .none: 0
        case .warp: 1
        case .sweep: 2
        case .tail: 3
        case .blaze: 4
        case .blazeTapered: 5
        case .blazeNoTrail: 6
        case .frozen: 7
        case .gradient: 8
        case .rainbow: 9
        case .teslaCoil: 10
        case .neon: 11
        case .aurora: 12
        case .silk: 13
        }
    }

    /// How long the shader draws after a move: each GLSL source's DURATION.
    var trailDuration: Double {
        switch self {
        case .none: 0
        case .warp, .sweep: 0.2
        case .tail: 0.09
        case .blaze, .rainbow: 0.5
        case .blazeTapered, .blazeNoTrail, .frozen: 0.3
        case .gradient: 0.25
        case .teslaCoil: 0.8
        case .neon, .aurora: 0.35
        case .silk: 0.24
        }
    }

    var family: CursorEffectFamily? {
        CursorEffectFamily.allCases.first { $0.effects.contains(self) }
    }

    /// Paint chips for the gallery; effects drawn in the cursor color show it.
    func swatches(cursor: PreviewRGB, aurora: (PreviewRGB, PreviewRGB)) -> [PreviewRGB] {
        switch self {
        case .none: []
        case .warp, .sweep, .tail, .silk, .blazeTapered, .blazeNoTrail: [cursor]
        case .blaze: [PreviewRGB(1.0, 0.725, 0.161), PreviewRGB(1.0, 0.0, 0.0)]
        case .frozen: [PreviewRGB(0.502, 0.98, 1.0), PreviewRGB(0.0, 0.0, 1.0)]
        case .gradient: [PreviewRGB(1.0, 0.843, 0.0), PreviewRGB(0.216, 1.0, 0.58), PreviewRGB(0.0, 0.663, 1.0)]
        case .rainbow: [PreviewRGB(1.0, 0.25, 0.3), PreviewRGB(1.0, 0.85, 0.2), PreviewRGB(0.25, 0.9, 0.45), PreviewRGB(0.3, 0.5, 1.0)]
        case .teslaCoil: [PreviewRGB(1.0, 0.5, 0.5), PreviewRGB(1.0, 0.2, 0.2)]
        case .neon: [PreviewRGB(0.0, 1.0, 1.0), PreviewRGB(1.0, 0.0, 1.0)]
        case .aurora: [aurora.0, aurora.1]
        }
    }

    /// The light the effect spills onto the gallery stage.
    func glow(cursor: PreviewRGB, aurora: (PreviewRGB, PreviewRGB)) -> PreviewRGB {
        let chips = swatches(cursor: cursor, aurora: aurora)
        guard let first = chips.first else { return cursor }
        return chips.dropFirst().reduce(first) { $0.mix($1, 0.5) }
    }
}
