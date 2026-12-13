//
//  ThemeRoomPainter+Roller.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    /// The handle starts offscreen. Ease in and out over the first and last
    /// tenth of the stroke, keeping the travel across the room nearly linear.
    var rollerX: Double {
        let t = min(progress / ThemeRoomTransition.strokeEnd, 1)
        let distance: Double
        if t < 0.1 {
            distance = 5 * t * t
        } else if t > 0.9 {
            distance = 0.9 - 5 * (1 - t) * (1 - t)
        } else {
            distance = t - 0.05
        }
        return span.lowerBound - 48 + (span.upperBound - span.lowerBound + 96) * distance / 0.9
    }

    /// A damped swing starting as the roller passes the object's pivot.
    func impulse(at x: Double) -> Double {
        let wave = pulse?.wave(at: x) ?? 0
        guard progress < 1 else { return wave }
        let crossing = (x - span.lowerBound + 48) / (span.upperBound - span.lowerBound + 96)
        let age = progress - ThemeRoomTransition.strokeEnd * (0.05 + 0.9 * crossing)
        guard age > 0 else { return wave }
        return wave + 1.6 * sin(age * 32) * exp(-age * 11) * min(1, (1 - progress) * 10)
    }

    func drawRoller(_ c: inout GraphicsContext) {
        let x = rollerX
        guard x + 48 > span.lowerBound, x - 48 < span.upperBound else { return }
        let top = ceiling + 5, bottom = floorY - 5
        let tint = p.cyan.mix(p.blue, 0.36)
        let paint = p.background.mix(tint, 0.55)
        var roll = c
        roll.translateBy(x: x, y: 0)
        // Gloss on the fresh side of the stroke and a soft contact shadow on the dry side.
        let strip = CGRect(x: -44, y: ceiling - 1, width: 44, height: 152 - ceiling)
        roll.fill(Path(strip), with: horizontalFade(tint.mix(.white, 0.4), [0, 0.055, 0.22], -44, 0))
        roll.fill(Path(strip.offsetBy(dx: 44, dy: 0)), with: horizontalFade(.black, [0.4, 0], 0, 18))
        for index in 0..<10 {
            let phase = fract(x / 50 + hash(index, 7))
            let point = pt(-8 - phase * 34, top + hash(index, 4) * (bottom - top))
            let size = sin(phase * .pi) * (1 + hash(index, 5) * 2.4)
            roll.fill(spark(at: point, size: size), with: solid(.white, 0.85))
        }

        // Bent chrome axle, with the grip leading the roller on its forward stroke.
        let steel = PreviewRGB(0.62, 0.68, 0.75)
        var axle = Path()
        axle.move(to: pt(0, top + 2))
        axle.addLine(to: pt(0, top - 1))
        axle.addQuadCurve(to: pt(3, top - 3), control: pt(0, top - 3))
        axle.addLine(to: pt(12, top - 3))
        axle.addQuadCurve(to: pt(15, top), control: pt(15, top - 3))
        axle.addLine(to: pt(15, bottom - 28))
        axle.addCurve(to: pt(28, bottom + 9), control1: pt(15, bottom - 14), control2: pt(25, bottom - 12))
        for (dx, width, color) in [(0.6, 3.4, steel.mix(.black, 0.7)), (0, 2.6, steel), (-0.6, 0.85, .white)] {
            roll.stroke(axle.offsetBy(dx: dx, dy: 0), with: solid(color), style: StrokeStyle(lineWidth: width, lineJoin: .round))
        }
        var grip = roll
        grip.translateBy(x: 28, y: bottom + 5)
        grip.rotate(by: .degrees(-11))
        let rubber = p.red.mix(PreviewRGB(1, 0.32, 0.18), 0.58)
        grip.fill(rounded(CGRect(x: -5, y: 0, width: 10, height: 46), 4),
                  with: horizontal([rubber.mix(.black, 0.2), rubber.mix(.white, 0.36), rubber, rubber.mix(.black, 0.5)], -5, 5))
        grip.fill(rounded(CGRect(x: -5.7, y: 2, width: 11.4, height: 3), 1), with: horizontal([steel, .white, steel, .black], -6, 6))
        for i in 0..<5 {
            grip.fill(rounded(CGRect(x: -4, y: 13 + Double(i) * 4, width: 8, height: 1.8), 0.9), with: solid(.black, 0.22))
        }

        let sleeve = rounded(CGRect(x: -7, y: top, width: 14, height: bottom - top), 3.5)
        roll.fill(sleeve.offsetBy(dx: 2, dy: 1), with: solid(.black, 0.24))
        roll.fill(sleeve, with: horizontal([paint.mix(.black, 0.5), paint, paint.mix(.white, 0.54),
                                           paint.mix(.white, 0.2), paint, paint.mix(.black, 0.55)], -7, 7))
        roll.stroke(sleeve, with: solid(.white, 0.45), lineWidth: 0.4)
        // Nap rotates with distance travelled, independent of frame rate.
        var fibers = Path()
        for i in 0..<120 {
            let angle = x / 7 + hash(i, 3) * 2 * .pi
            guard cos(angle) > 0 else { continue }
            let point = pt(6.6 * sin(angle), top + 3 + hash(i, 8) * (bottom - top - 6))
            fibers.move(to: point)
            fibers.addLine(to: pt(point.x, point.y + 1.2))
        }
        roll.stroke(fibers, with: solid(.white, 0.32), style: StrokeStyle(lineWidth: 0.65, lineCap: .round))
    }
}
