//
//  KeyRepeatScene.swift
//  rootshell
//
//  The desk at the top of Settings → Key Repeat, seen from the chair: hands on
//  a keyboard, and a screen that prints what a held key sends, when it sends
//  it. The scene is raymarched in KeyRepeatDesk.metal; this file holds what
//  the shader and the app both need to agree on: the camera, the board's
//  shape for each rig, and the values handed to the shader each frame.
//

import SwiftUI

// MARK: - Palette

nonisolated struct KeyRepeatPalette: Equatable, Sendable {
    var background: PreviewRGB
    var foreground: PreviewRGB
    var cursor: PreviewRGB
    /// ANSI 0–7.
    var ansi: [PreviewRGB]
    /// The app's accent, for the board's lighting.
    var accent: PreviewRGB

    var isLight: Bool { background.luminance > 0.5 }
    var red: PreviewRGB { ansi[1] }
    var green: PreviewRGB { ansi[2] }
    var yellow: PreviewRGB { ansi[3] }
    var blue: PreviewRGB { ansi[4] }
    var magenta: PreviewRGB { ansi[5] }
    var cyan: PreviewRGB { ansi[6] }
    var dim: PreviewRGB { foreground.mix(background, 0.55) }

    /// The room's wall, a step off the terminal's own background.
    var wall: PreviewRGB { isLight ? background.mix(yellow, 0.06).mix(.black, 0.04) : background.mix(blue, 0.1).mix(.white, 0.04) }
    /// Desk wood, warmed by the theme as the furniture in the theme's room is.
    var wood: PreviewRGB {
        yellow.mix(red, 0.35).mix(PreviewRGB(0.45, 0.3, 0.2), 0.5).mix(.black, isLight ? 0.05 : 0.3)
    }
}

// MARK: - Rig

/// What sits on the desk.
nonisolated enum KeyRepeatRig: Int, CaseIterable, Sendable {
    /// An enthusiast's board in the theme's colors.
    case custom
    /// Per-key lighting and a wide monitor.
    case gamer
    /// A slim aluminium board under a studio display.
    case lowProfile
    case laptop
    /// A beige board and a tube monitor.
    case retro
}

/// A rig's keyboard as a solid, in key units. The shader builds the same solid from these numbers.
nonisolated struct KeyRepeatBoard: Sendable {
    let rig: KeyRepeatRig

    /// Keycap height above the plate.
    var capHeight: Double { [0.5, 0.54, 0.17, 0.08, 0.62][rig.rawValue] }
    /// How far a cap's top is inset from its foot on each side.
    var taper: Double { [0.13, 0.12, 0.045, 0.03, 0.17][rig.rawValue] }
    /// Half the space between neighbouring caps.
    var gap: Double { [0.035, 0.035, 0.075, 0.085, 0.035][rig.rawValue] }
    var travel: Double { [0.2, 0.2, 0.09, 0.045, 0.24][rig.rawValue] }
    /// The case's margin around the keys.
    var border: Double { [0.34, 0.42, 0.3, 2.2, 0.85][rig.rawValue] }
    /// The margin toward the sitter; a laptop's is its palm rest.
    var front: Double { rig == .laptop ? 5.6 : border }
    var capRadius: Double { [0.14, 0.14, 0.13, 0.11, 0.1][rig.rawValue] }
    /// How far the case stands proud of the plate.
    var lip: Double { [0.1, 0.1, 0.04, 0.0, 0.16][rig.rawValue] }
    /// How deeply the caps' tops are scooped.
    var dish: Double { [0.05, 0.055, 0.012, 0.008, 0.07][rig.rawValue] }
    private var plateBase: Double { [0.42, 0.5, 0.14, 0.5, 0.62][rig.rawValue] }
    private var plateSlope: Double { [0.085, 0.1, 0.04, 0, 0.14][rig.rawValue] }

    /// The plate's height above the desk; boards tilt up toward the far rows.
    func plateY(_ z: Double) -> Double { plateBase + plateSlope * z }

    /// The top of a keycap at depth `z`, pressed `travel` of the way down.
    func capTopY(z: Double, travel: Double) -> Double {
        plateY(z) + capHeight - 0.6 * dish - self.travel * travel
    }

    var shaderShape: [Shader.Argument] {
        [.float4(capHeight, taper, gap, travel), .float4(border, capRadius, plateBase, plateSlope)]
    }

    /// The keycap's top as the camera sees it, for touches.
    func topFace(_ index: Int, camera: KeyRepeatCamera) -> Path {
        let key = KeyRepeatKeyboard.keys[index]
        let z = Double(KeyRepeatKeyboard.rows - 1 - key.row)
        let inset = gap + taper
        let corners = [(key.x + inset, z + inset), (key.x + key.width - inset, z + inset),
                       (key.x + key.width - inset, z + 1 - inset), (key.x + inset, z + 1 - inset)]
        var path = Path()
        for (step, corner) in corners.enumerated() {
            let point = camera.project(KeyRepeatPoint(corner.0, capTopY(z: corner.1, travel: 0), corner.1))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - Camera

nonisolated struct KeyRepeatPoint: Equatable, Sendable {
    var x: Double
    var y: Double
    var z: Double

    init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x; self.y = y; self.z = z
    }

    static func + (a: KeyRepeatPoint, b: KeyRepeatPoint) -> KeyRepeatPoint { KeyRepeatPoint(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: KeyRepeatPoint, b: KeyRepeatPoint) -> KeyRepeatPoint { KeyRepeatPoint(a.x - b.x, a.y - b.y, a.z - b.z) }
    static func * (a: KeyRepeatPoint, s: Double) -> KeyRepeatPoint { KeyRepeatPoint(a.x * s, a.y * s, a.z * s) }
    var length: Double { (x * x + y * y + z * z).squareRoot() }
    func dot(_ other: KeyRepeatPoint) -> Double { x * other.x + y * other.y + z * other.z }
    func cross(_ o: KeyRepeatPoint) -> KeyRepeatPoint { KeyRepeatPoint(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x) }
    var unit: KeyRepeatPoint { self * (1 / max(length, 1e-6)) }
    func mix(_ other: KeyRepeatPoint, _ t: Double) -> KeyRepeatPoint { self + (other - self) * t }
}

/// The view from the chair. Desk space is in key units: x across the board
/// from its left edge, y up from the desk, z away from the sitter from the
/// board's near edge.
nonisolated struct KeyRepeatCamera: Sendable {
    static let designWidth = 360.0
    static let designHeight = 250.0

    let size: CGSize
    /// Card points per design point.
    let k: Double
    let eye: KeyRepeatPoint
    let yaw: Double
    let pitch: Double
    let focal: Double
    let center: CGPoint
    private let forward: KeyRepeatPoint
    private let right: KeyRepeatPoint
    private let up: KeyRepeatPoint

    init(size: CGSize, rig: KeyRepeatRig) {
        self.size = size
        k = min(size.width / Self.designWidth, size.height / Self.designHeight)
        eye = KeyRepeatPoint(KeyRepeatKeyboard.columns / 2, 22, -12.5)
        yaw = 0
        pitch = 55 * .pi / 180
        focal = 350 * k
        center = CGPoint(x: size.width / 2, y: size.height - 120 * k)
        forward = KeyRepeatPoint(sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch))
        right = KeyRepeatPoint(cos(yaw), 0, -sin(yaw))
        up = forward.cross(right)
    }

    /// Distance from the eye along its line of sight.
    func depth(_ p: KeyRepeatPoint) -> Double { (p - eye).dot(forward) }

    func project(_ p: KeyRepeatPoint) -> CGPoint {
        let d = p - eye
        let depth = max(0.5, d.dot(forward))
        return CGPoint(x: center.x + focal * d.dot(right) / depth, y: center.y - focal * d.dot(up) / depth)
    }

    func shaderArguments(displayScale: Double) -> [Shader.Argument] {
        [.float3(eye.x, eye.y, eye.z), .float4(yaw, pitch, focal, displayScale), .float2(center.x, center.y)]
    }
}

// MARK: - Scene

nonisolated enum KeyRepeatScene {
    /// The screen panel: where its bottom edge stands, how big it is, and how far it leans back.
    struct Panel {
        var origin: KeyRepeatPoint
        var width: Double
        var height: Double
        var tilt: Double
        /// The strip across the bottom of the glass that the terminal artwork covers.
        var terminalWidth: Double
    }

    static func panel(rig: KeyRepeatRig) -> Panel {
        switch rig {
        case .laptop: Panel(origin: KeyRepeatPoint(8, 0.6, 6.0), width: 20.4, height: 13.5, tilt: 0.44, terminalWidth: 19.4)
        case .retro: Panel(origin: KeyRepeatPoint(8, 3.3, 8.4), width: 19, height: 14, tilt: 0.16, terminalWidth: 17.6)
        case .gamer: Panel(origin: KeyRepeatPoint(8, 1.3, 7.6), width: 38, height: 16, tilt: 0.34, terminalWidth: 23.6)
        default: Panel(origin: KeyRepeatPoint(8, 1.3, 7.6), width: 30, height: 17, tilt: 0.34, terminalWidth: 23.6)
        }
    }

    /// The drawn key under a point on the card, for touches.
    static func key(at point: CGPoint, size: CGSize, rig: KeyRepeatRig) -> Int? {
        let board = KeyRepeatBoard(rig: rig)
        let camera = KeyRepeatCamera(size: size, rig: rig)
        return KeyRepeatKeyboard.keys.indices.first { board.topFace($0, camera: camera).contains(point) }
    }

    /// How brightly each key answers the characters just sent: a ring spreads from the key that sent it.
    static func lighting(_ frame: KeyRepeatFrame, reduceMotion: Bool) -> [Double] {
        let keys = KeyRepeatKeyboard.keys
        var levels = Array(repeating: 0.0, count: keys.count)
        guard !reduceMotion else {
            if let held = frame.held { levels[held] = 1 }
            return levels
        }
        let speed = 15.0, width = 1.25, life = 0.8
        for pulse in frame.pulses {
            let age = frame.now - pulse.time
            guard age >= 0, age < life else { continue }
            let origin = KeyRepeatReach.keyCenter(pulse.key)
            let fade = (1 - age / life) * (pulse.isFirst ? 1 : 0.8)
            let front = age * speed
            for index in keys.indices {
                let center = KeyRepeatReach.keyCenter(index)
                let dx = center.x - origin.x, dz = center.z - origin.z
                let offset = ((dx * dx + dz * dz).squareRoot() - front) / width
                guard abs(offset) < 2 else { continue }
                levels[index] = max(levels[index], exp(-offset * offset) * fade)
            }
        }
        // While the delay runs, the held key charges.
        if let held = frame.held, frame.timing.isEnabled, keys[held].repeats {
            let charge = frame.isRepeating ? 1 : min(1, frame.heldFor / max(frame.timing.delay, 0.01))
            levels[held] = max(levels[held], 0.35 + 0.65 * charge * charge)
        }
        return levels
    }

    /// Which key is at each quarter unit of each row, nearest row first, so the shader finds a key without searching.
    static let lookup: [Float] = {
        var table: [Float] = []
        for near in 0..<KeyRepeatKeyboard.rows {
            let row = KeyRepeatKeyboard.rows - 1 - near
            for column in 0..<64 {
                let x = (Double(column) + 0.5) / 4
                let index = KeyRepeatKeyboard.keys.firstIndex { $0.row == row && x >= $0.x && x < $0.x + $0.width } ?? 0
                table.append(Float(index))
            }
        }
        return table
    }()

    /// The shader for one frame. `art` says where the flat artwork sits in the layer the effect is applied to.
    static func shader(_ function: ShaderFunction, size: CGSize, frame: KeyRepeatFrame, rig: KeyRepeatRig, palette: KeyRepeatPalette,
                       art: KeyRepeatArtLayout, time: Double, reduceMotion: Bool, displayScale: Double) -> Shader {
        let board = KeyRepeatBoard(rig: rig)
        let camera = KeyRepeatCamera(size: size, rig: rig)
        let panel = panel(rig: rig)
        let night = !palette.isLight
        let levels = lighting(frame, reduceMotion: reduceMotion)
        var keys: [Float] = []
        keys.reserveCapacity(KeyRepeatKeyboard.keys.count * 5)
        for (index, key) in KeyRepeatKeyboard.keys.enumerated() {
            keys.append(contentsOf: [Float(key.x), Float(key.width), Float(KeyRepeatKeyboard.rows - 1 - key.row),
                                     Float(frame.travel[index]), Float(levels[index])])
        }
        let hands = KeyRepeatHandPose.data(left: frame.left, right: frame.right, travel: frame.travel, board: board)

        let backlight: Double
        switch rig {
        case .gamer: backlight = 1
        case .retro: backlight = 0
        default: backlight = night ? 0.7 : 0.12
        }
        let caseColor: PreviewRGB
        let matColor: PreviewRGB
        switch rig {
        case .custom:
            caseColor = night ? palette.background.mix(palette.foreground, 0.28) : palette.foreground.mix(palette.background, 0.5)
            matColor = night ? palette.background.mix(.black, 0.25).mix(palette.magenta, 0.08) : palette.foreground.mix(palette.background, 0.6).mix(palette.blue, 0.1)
        case .gamer:
            caseColor = PreviewRGB(0.06, 0.06, 0.07)
            matColor = PreviewRGB(0.05, 0.05, 0.06)
        case .lowProfile, .laptop:
            caseColor = night ? PreviewRGB(0.46, 0.47, 0.5) : PreviewRGB(0.84, 0.85, 0.87)
            matColor = night ? PreviewRGB(0.16, 0.16, 0.18) : PreviewRGB(0.7, 0.69, 0.67)
        case .retro:
            caseColor = PreviewRGB(0.84, 0.8, 0.7)
            matColor = PreviewRGB(0.2, 0.2, 0.2)
        }
        let sleeve = night ? palette.magenta.mix(palette.background, 0.35) : palette.blue.mix(.white, 0.1)
        let mug = rig == .gamer ? PreviewRGB(0.08, 0.08, 0.1) : (night ? palette.magenta.mix(palette.background, 0.2) : palette.red.mix(.white, 0.2))
        func color(_ c: PreviewRGB) -> Shader.Argument { .color(c.color()) }
        let terminalHeight = panel.terminalWidth * art.terminal.height / max(art.terminal.width, 1)

        var arguments: [Shader.Argument] = [
            .float2(size.width, size.height),
            .float4(reduceMotion ? 3.4 : time, Double(rig.rawValue), night ? 1 : 0, rig == .gamer ? 1 : 0),
        ]
        arguments += camera.shaderArguments(displayScale: displayScale)
        arguments += board.shaderShape
        arguments += [
            .float4(board.lip, board.dish, backlight, board.front),
            .float4(panel.origin.x, panel.origin.y, panel.origin.z, panel.tilt),
            .float4(panel.width, panel.height, panel.terminalWidth, terminalHeight),
            .float4(art.terminal.minX, art.terminal.minY, art.terminal.width, art.terminal.height),
            .float4(art.caps.minX, art.caps.minY, art.caps.width, art.caps.height),
            .float4(art.legends.minX, art.legends.minY, art.legends.width, art.legends.height),
            color(palette.background), color(palette.foreground), color(rig == .custom ? palette.accent : PreviewRGB(1, 0.97, 0.92)),
            color(palette.wall), color(palette.wood), color(caseColor), color(matColor), color(sleeve), color(mug),
            .floatArray(keys), .floatArray(lookup), .floatArray(hands),
        ]
        return Shader(function: function, arguments: arguments)
    }
}
