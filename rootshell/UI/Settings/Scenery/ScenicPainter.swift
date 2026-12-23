//
//  ScenicPainter.swift
//  rootshell
//
//  Brushes for the landscapes in Settings: rolling land, trees, and lit
//  windows, in a theme's colors by day or night. Units are the caller's, with
//  y up from the ground.
//

import SwiftUI

nonisolated struct ScenicPainter {
    let look: ScenicLook
    let period: Double
    let height: Double

    var p: ThemeRoomPalette { look.palette }
    var night: Bool { !look.isDay }
    var haze: PreviewRGB { look.sky.low.mix(look.haze, night ? 0.35 : 0.1) }
    var lamp: PreviewRGB { look.lamp }

    // MARK: Drawing

    func hash(_ index: Int, _ salt: Int) -> Double {
        var z = UInt64(bitPattern: Int64(index &* 7919 &+ salt &* 104_729 &+ 11)) &* 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }

    /// Draws something centered on `x`, and again at the other end when it crosses the seam.
    func place(_ c: inout GraphicsContext, _ x: Double, reach: Double, _ draw: (inout GraphicsContext) -> Void) {
        for shift in [0, -period, period] where x + shift + reach > 0 && x + shift - reach < period {
            var local = c
            local.translateBy(x: x + shift, y: 0)
            draw(&local)
        }
    }

    func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
    func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double = 0) -> Path {
        let r = CGRect(x: x, y: y, width: w, height: h)
        return radius > 0 ? Path(roundedRect: r, cornerRadius: radius) : Path(r)
    }
    func disc(_ x: Double, _ y: Double, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
    func poly(_ points: [(Double, Double)]) -> Path {
        var path = Path()
        for (index, point) in points.enumerated() {
            if index == 0 { path.move(to: pt(point.0, point.1)) } else { path.addLine(to: pt(point.0, point.1)) }
        }
        path.closeSubpath()
        return path
    }

    /// A gradient from `low` up to `high`, in metres.
    func rise(_ colors: [PreviewRGB], _ low: Double, _ high: Double, _ opacity: Double = 1) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors.map { $0.color(opacity) }), startPoint: pt(0, low), endPoint: pt(0, high))
    }
    func across(_ colors: [PreviewRGB], _ left: Double, _ right: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors.map { $0.color() }), startPoint: pt(left, 0), endPoint: pt(right, 0))
    }
    func fade(_ color: PreviewRGB, _ stops: [Double], _ low: Double, _ high: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: stops.map { color.color($0) }), startPoint: pt(0, low), endPoint: pt(0, high))
    }
    func glow(_ c: inout GraphicsContext, _ x: Double, _ y: Double, _ radius: Double, _ color: PreviewRGB, _ opacity: Double) {
        c.fill(disc(x, y, radius), with: .radialGradient(Gradient(stops: [
            .init(color: color.color(opacity), location: 0), .init(color: color.color(opacity * 0.35), location: 0.4), .init(color: color.color(0), location: 1),
        ]), center: pt(x, y), startRadius: 0, endRadius: radius))
    }

    /// Rolling ground that meets itself at the seam: only whole waves fit the strip.
    func rolling(_ base: Double, _ swell: Double, waves: Double, phase: Double) -> (Double) -> Double {
        let turn = 2 * Double.pi / period
        return { x in
            base + swell * (0.55 * sin(turn * waves * x + phase) + 0.3 * sin(turn * (waves * 2 + 1) * x + phase * 1.7) + 0.15 * sin(turn * (waves * 5 + 2) * x + phase * 2.9))
        }
    }
    func land(_ height: (Double) -> Double) -> Path {
        var path = Path()
        path.move(to: pt(-1, -1))
        var x = -1.0
        while x <= period + 1 {
            path.addLine(to: pt(x, height(x)))
            x += period / 480
        }
        path.addLine(to: pt(period + 1, -1))
        path.closeSubpath()
        return path
    }

    // MARK: Trees

    func fir(_ c: inout GraphicsContext, _ base: Double, _ size: Double, _ color: PreviewRGB, snow: PreviewRGB? = nil) {
        c.fill(rect(-size * 0.025, base - 0.1, size * 0.05, size * 0.2 + 0.1), with: .color(color.mix(.black, 0.45).color()))
        for (foot, tip, half) in [(0.10, 0.52, 0.25), (0.28, 0.70, 0.205), (0.47, 0.86, 0.155), (0.65, 1.0, 0.10)] {
            var tier = Path()
            tier.move(to: pt(0, base + size * tip))
            tier.addQuadCurve(to: pt(size * half, base + size * foot), control: pt(size * half * 0.42, base + size * (foot + 0.12)))
            // A ragged lower edge.
            for step in 1...5 {
                let x = size * half * (1 - Double(step) * 0.4)
                tier.addQuadCurve(to: pt(x, base + size * (foot + (step == 5 ? 0 : 0.012 * Double(step % 2)))),
                                  control: pt(x + size * half * 0.2, base + size * (foot - 0.035)))
            }
            tier.addQuadCurve(to: pt(0, base + size * tip), control: pt(-size * half * 0.42, base + size * (foot + 0.12)))
            c.fill(tier, with: across([color.mix(lit, 0.22), color, color.mix(.black, 0.28)], -size * half, size * half))
            if let snow {
                var cap = Path()
                cap.move(to: pt(0, base + size * tip))
                cap.addQuadCurve(to: pt(size * half * 0.62, base + size * (foot + 0.13)), control: pt(size * half * 0.3, base + size * (foot + 0.18)))
                cap.addQuadCurve(to: pt(0, base + size * (foot + 0.2)), control: pt(size * half * 0.3, base + size * (foot + 0.22)))
                cap.addQuadCurve(to: pt(-size * half * 0.8, base + size * (foot + 0.07)), control: pt(-size * half * 0.4, base + size * (foot + 0.17)))
                cap.addQuadCurve(to: pt(0, base + size * tip), control: pt(-size * half * 0.36, base + size * (foot + 0.17)))
                c.fill(cap, with: .color(snow.color(0.94)))
            }
        }
    }

    var lit: PreviewRGB { night ? PreviewRGB(0.45, 0.52, 0.78) : PreviewRGB(1, 0.98, 0.78) }

    /// A broadleaf tree: one crown of soft lobes, lit from the upper left, with leaves picked out along its shoulders.
    func oak(_ c: inout GraphicsContext, _ base: Double, _ size: Double, _ color: PreviewRGB, _ salt: Int) {
        let bark = PreviewRGB(0.34, 0.25, 0.18).mix(.black, night ? 0.55 : 0.05)
        var trunk = Path()
        trunk.move(to: pt(-size * 0.065, base - 0.1))
        trunk.addQuadCurve(to: pt(-size * 0.03, base + size * 0.5), control: pt(-size * 0.03, base + size * 0.12))
        trunk.addLine(to: pt(size * 0.03, base + size * 0.5))
        trunk.addQuadCurve(to: pt(size * 0.065, base - 0.1), control: pt(size * 0.03, base + size * 0.12))
        c.fill(trunk, with: across([bark.mix(lit, 0.15), bark.mix(.black, 0.3)], -size * 0.045, size * 0.045))
        var crown = Path()
        for index in 0..<13 {
            let turn = Double(index) / 13 * 2 * .pi, wobble = hash(index, salt)
            let reach = 0.215 + 0.03 * wobble
            crown.addPath(disc(cos(turn) * reach * size * 1.02, base + (0.60 + sin(turn) * reach * 0.98) * size, (0.088 + 0.035 * hash(index, salt + 3)) * size))
        }
        crown.addPath(disc(0, base + size * 0.60, size * 0.25))
        c.fill(crown, with: .radialGradient(Gradient(colors: [color.mix(lit, night ? 0.20 : 0.36).color(), color.color(), color.mix(.black, 0.34).color()]),
                                            center: pt(-size * 0.11, base + size * 0.76), startRadius: 0, endRadius: size * 0.52))
        var leaves = c
        leaves.clip(to: crown)
        for index in 0..<34 {
            let turn = hash(index, salt + 7) * 2 * .pi, reach = sqrt(hash(index, salt + 8)) * 0.27 * size
            let x = cos(turn) * reach, y = base + size * 0.60 + sin(turn) * reach
            var tuft = Path()
            let r = size * (0.022 + 0.02 * hash(index, salt + 9))
            tuft.move(to: pt(x - r, y - r * 0.3))
            tuft.addQuadCurve(to: pt(x, y - r * 0.15), control: pt(x - r * 0.5, y + r * 0.9))
            tuft.addQuadCurve(to: pt(x + r, y - r * 0.3), control: pt(x + r * 0.5, y + r * 0.9))
            let sunny = (y - base - size * 0.6) - x * 0.7 > -size * 0.02
            leaves.stroke(tuft, with: .color((sunny ? color.mix(lit, night ? 0.32 : 0.5) : color.mix(.black, 0.42)).color(0.75)),
                          style: StrokeStyle(lineWidth: size * 0.010, lineCap: .round))
        }
    }

    func shrub(_ c: inout GraphicsContext, _ base: Double, _ size: Double, _ color: PreviewRGB, _ salt: Int) {
        var body = Path()
        for index in 0..<5 {
            body.addPath(disc((Double(index) - 2) * size * 0.27, base + size * (0.10 + 0.16 * hash(index, salt + 5)), size * (0.24 + 0.12 * hash(index, salt))))
        }
        c.fill(body, with: rise([color.mix(.black, 0.36), color, color.mix(lit, 0.28)], base - size * 0.1, base + size * 0.55))
    }

    func grass(_ c: inout GraphicsContext, count: Int, height tall: Double, color: PreviewRGB, salt: Int) {
        var dark = Path(), light = Path()
        for index in 0..<count {
            let x = (Double(index) + hash(index, salt)) / Double(count) * period
            let h = tall * (0.5 + 0.7 * hash(index, salt + 1)), lean = (hash(index, salt + 2) - 0.4) * h * 0.7
            var blade = Path()
            blade.move(to: pt(x - 0.02, -0.1))
            blade.addQuadCurve(to: pt(x + lean, h), control: pt(x, h * 0.6))
            blade.addQuadCurve(to: pt(x + 0.03, -0.1), control: pt(x + 0.04, h * 0.6))
            blade.closeSubpath()
            if index % 3 == 0 { light.addPath(blade) } else { dark.addPath(blade) }
        }
        c.fill(dark, with: rise([color.mix(.black, 0.4), color], 0, tall))
        c.fill(light, with: rise([color.mix(.black, 0.2), color.mix(lit, 0.35)], 0, tall))
    }

    /// Windows lit in a grid, some dark; returns nothing, but the lit ones glow by night.
    func windows(_ c: inout GraphicsContext, x: Double, y: Double, columns: Int, rows: Int, step: CGSize, pane: CGSize, salt: Int, wall: PreviewRGB) {
        var on = Path(), cool = Path(), off = Path()
        for row in 0..<rows {
            for column in 0..<columns {
                let r = rect(x + Double(column) * step.width, y + Double(row) * step.height, pane.width, pane.height)
                let roll = hash(row * 37 + column, salt)
                if night, roll < 0.42 { on.addPath(r) } else if night, roll < 0.47 { cool.addPath(r) } else { off.addPath(r) }
            }
        }
        c.fill(off, with: .color(night ? wall.mix(.black, 0.35).color() : wall.mix(PreviewRGB(0.32, 0.46, 0.66), 0.62).color()))
        c.fill(on, with: .color(lamp.mix(.white, 0.1).color(0.95)))
        c.fill(cool, with: .color(p.cyan.mix(.white, 0.45).color(0.9)))
    }
}
