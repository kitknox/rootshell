//
//  ThemeRoomPainter+Station.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawGalaxy(_ c: inout GraphicsContext, _ g: CGRect) {
        var disk = c
        disk.translateBy(x: g.minX + g.width * 0.59, y: g.minY + 26)
        disk.rotate(by: .degrees(-17))
        disk.scaleBy(x: 1, y: 0.41)
        glow(&disk, .zero, 54, p.magenta, 0.63)
        if !reduceMotion {
            disk.rotate(by: .degrees((time * 3.6).truncatingRemainder(dividingBy: 360)))
        }
        var bands = Path(), dust = Path()
        for arm in 0...2 {
            for i in 0...48 {
                let r = Double(i)
                let a = Double(arm) * .pi * 2 / 3 + 4.2 * log(1 + r * 0.086)
                let star = pt(r * cos(a), r * sin(a))
                if i == 0 { bands.move(to: star) } else { bands.addLine(to: star) }
                let u = star.x + 8 * hash(i, arm) - 4
                let v = star.y + 8 * hash(i, 31 + arm) - 4
                dust.addEllipse(in: CGRect(x: u, y: v, width: 1.1, height: 1.8))
            }
        }
        for (width, alpha) in [(12.0, 0.1), (6.0, 0.22), (2.0, 0.5)] {
            disk.stroke(bands, with: solid(p.cyan.mix(.white, 0.38), alpha), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        disk.fill(dust, with: solid(.white, 0.74))
        glow(&disk, .zero, 22, lampLight, 0.98)
        disk.fill(circle(.zero, 5), with: solid(.white))
    }

    func drawConstellations(_ c: inout GraphicsContext, _ g: CGRect) {
        // A seven-star dipper over a silhouette of pines.
        let stars = [pt(38, 15), pt(53, 9), pt(66, 12), pt(77, 23), pt(87, 36), pt(111, 33), pt(118, 15)]
        var sky = c
        sky.translateBy(x: g.minX, y: g.minY)
        var lines = Path()
        lines.addLines(stars + [stars[3]])
        sky.stroke(lines, with: solid(p.cyan.mix(.white, 0.5), 0.56), lineWidth: 0.7)
        for (i, star) in stars.enumerated() {
            let twinkle = reduceMotion ? 0.5 : 0.5 + 0.5 * sin(time * 1.64 - Double(i) * 0.78)
            glow(&sky, star, 7, p.cyan, 0.36 + twinkle * 0.32)
            sky.fill(spark(at: star, size: 1.9 + 1.7 * twinkle), with: solid(.white))
        }
        for i in 0..<19 {
            let x = Double(i) * 8
            fir(&sky, x: x, base: g.height, height: 9 + 12 * hash(i, 78), color: PreviewRGB(0.02, 0.04, 0.09))
        }
    }

    func drawOrbiter(_ c: inout GraphicsContext, _ g: CGRect) {
        let t = reduceMotion ? 0.0 : time
        let blue = p.blue.mix(PreviewRGB(0.1, 0.4, 0.95), 0.52)
        let planet = pt(g.midX - 28, g.maxY + 58)
        let rim = circle(planet, 91)
        c.stroke(rim, with: solid(blue, 0.36), lineWidth: 5)
        c.fill(rim, with: vertical([blue.mix(.white, 0.85), blue, blue.mix(.black, 0.87)], g.maxY - 33, g.maxY))
        var clouds = c
        clouds.clip(to: rim)
        for i in 0..<14 {
            let x = g.minX + fract(hash(i, 81) + t * 0.011) * (g.width + 40) - 20
            let y = g.maxY - 32 + hash(i, 79) * 25
            softEllipse(&clouds, CGRect(x: x - 18, y: y, width: 36, height: 3.5), .white, 0.32)
        }
        var satellite = c
        satellite.translateBy(x: g.midX + 18 + 14 * cos(t * 0.27), y: g.minY + 22 + 3 * sin(t * 0.32))
        satellite.rotate(by: .degrees(18 + 8 * sin(t * 0.19)))
        let silver = PreviewRGB(0.82, 0.86, 0.98)
        satellite.fill(Path(CGRect(x: -17, y: -1, width: 34, height: 2)), with: solid(silver))
        for side in [-1.0, 1.0] {
            let panel = CGRect(x: side * 17 - 8, y: -5, width: 16, height: 10)
            satellite.fill(Path(panel), with: vertical([blue.mix(.black, 0.36), blue], -5, 5))
            satellite.stroke(Path(panel), with: solid(silver), lineWidth: 0.8)
            var grid = Path()
            for i in 1...3 {
                grid.addRect(CGRect(x: panel.minX + 4 * Double(i), y: -5, width: 0.45, height: 10))
            }
            grid.addRect(CGRect(x: panel.minX, y: 0, width: 16, height: 0.45))
            satellite.fill(grid, with: solid(.white, 0.62))
        }
        satellite.fill(rounded(CGRect(x: -5, y: -8, width: 10, height: 16), 1.5),
                       with: horizontal([silver, .white, brass, brass.mix(.black, 0.5)], -5, 5))
        satellite.fill(Path(CGRect(x: -0.5, y: -12, width: 1, height: 5)), with: solid(silver))
        satellite.fill(Path(ellipseIn: CGRect(x: -5, y: -13, width: 10, height: 4)), with: solid(silver))
        glow(&satellite, pt(0, 7), 4, p.red, 0.52 + 0.43 * sin(t * 3.2))
    }
}
