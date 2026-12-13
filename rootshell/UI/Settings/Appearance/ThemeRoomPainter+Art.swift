//
//  ThemeRoomPainter+Art.swift
//  rootshell
//
//  What hangs on the room's wall above the sofa.
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawArt(_ c: inout GraphicsContext) {
        let frame = ThemeRoomScene.artFrame
        switch room.art {
        case .neon: drawNeon(&c, frame)
        case .hashNeon: drawHashNeon(&c, center: CGPoint(x: frame.midX, y: frame.midY))
        case .binaryClock: drawBinaryClock(&c, frame: frame)
        default: drawFramedArt(&c, frame)
        }
    }

    // MARK: Framed

    private func drawFramedArt(_ c: inout GraphicsContext, _ frame: CGRect) {
        let molding: PreviewRGB = room.art == .chalkboard ? p.wood : (night ? p.yellow.mix(p.wood, 0.6) : p.wood.mix(.black, 0.2))
        let outer = frame.insetBy(dx: -3.4, dy: -3.4)
        // Hung on wire from the picture rail.
        let hook = CGPoint(x: frame.midX, y: 9.4)
        var wire = Path()
        wire.move(to: CGPoint(x: outer.minX + 10, y: outer.minY))
        wire.addLine(to: hook)
        wire.addLine(to: CGPoint(x: outer.maxX - 10, y: outer.minY))
        c.stroke(wire, with: solid(p.foreground, 0.3), lineWidth: 0.35)
        c.fill(circle(hook, 0.9), with: solid(brass))
        wallShadow(&c, outer, radius: 0.6, opacity: night ? 0.5 : 0.3)

        // Mitered molding, each side catching its own light.
        let o = (tl: CGPoint(x: outer.minX, y: outer.minY), tr: CGPoint(x: outer.maxX, y: outer.minY),
                 bl: CGPoint(x: outer.minX, y: outer.maxY), br: CGPoint(x: outer.maxX, y: outer.maxY))
        let i = (tl: CGPoint(x: frame.minX, y: frame.minY), tr: CGPoint(x: frame.maxX, y: frame.minY),
                 bl: CGPoint(x: frame.minX, y: frame.maxY), br: CGPoint(x: frame.maxX, y: frame.maxY))
        c.fill(poly([o.tl, o.tr, i.tr, i.tl]), with: solid(molding.mix(.white, 0.24)))
        c.fill(poly([o.tl, i.tl, i.bl, o.bl]), with: solid(molding.mix(.white, 0.08)))
        c.fill(poly([o.tr, o.br, i.br, i.tr]), with: solid(molding.mix(.black, 0.14)))
        c.fill(poly([o.bl, i.bl, i.br, o.br]), with: solid(molding.mix(.black, 0.26)))
        c.stroke(Path(outer), with: .color(.black.opacity(0.22)), lineWidth: 0.3)

        c.stroke(Path(outer.insetBy(dx: 1.25, dy: 1.25)), with: solid(brass.mix(.white, 0.24)), lineWidth: 0.45)
        c.stroke(Path(frame.insetBy(dx: -0.55, dy: -0.55)), with: solid(.black, 0.5), lineWidth: 0.8)
        var art = c
        art.clip(to: Path(frame))
        if [.abstract, .wave, .flower, .rainbow].contains(room.art) {
            // Works on paper sit inside a mat, a size down.
            art.fill(Path(frame), with: solid(PreviewRGB(0.97, 0.96, 0.93).mix(.black, night ? 0.1 : 0)))
            art.translateBy(x: frame.midX, y: frame.midY)
            art.scaleBy(x: 0.84, y: 0.84)
            art.translateBy(x: -frame.midX, y: -frame.midY)
            art.fill(Path(frame.insetBy(dx: -0.5, dy: -0.5)), with: .color(.black.opacity(0.22)))
            art.clip(to: Path(frame))
        }
        switch room.art {
        case .abstract: drawAbstract(&art, frame)
        case .wave: drawGreatWave(&art, frame)
        case .code: drawCodePoster(&art, frame)
        case .moon: drawMoonlight(&art, frame)
        case .flower: drawFlowers(&art, frame)
        case .chalkboard: drawChalkboard(&art, frame)
        case .rainbow: drawRainbow(&art, frame)
        case .prompt: drawPromptPoster(&art, frame)
        case .neon, .hashNeon, .binaryClock: break
        }

        if room.art != .chalkboard {
            // Glass over the picture.
            var glass = c
            glass.clip(to: Path(frame))
            glass.fill(poly([CGPoint(x: frame.minX + 9, y: frame.minY), CGPoint(x: frame.minX + 23, y: frame.minY),
                             CGPoint(x: frame.minX + 3, y: frame.maxY), CGPoint(x: frame.minX - 11, y: frame.maxY)]),
                       with: .color(.white.opacity(night ? 0.05 : 0.1)))
        }
        c.fill(Path(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 1.8)), with: verticalFade(.black, [0.3, 0], frame.minY, frame.minY + 1.8))
        c.stroke(Path(frame), with: .color(.black.opacity(0.3)), lineWidth: 0.4)
        // A brass gallery light mounted just above the frame.
        let bar = CGRect(x: frame.midX - 13, y: outer.minY - 2.6, width: 26, height: 3.6)
        c.fill(rounded(bar, 1.4), with: vertical([brass.mix(.white, 0.45), brass, brass.mix(.black, 0.45)], bar.minY, bar.maxY))
        if night {
            let beam = poly([pt(bar.minX, bar.maxY), pt(bar.maxX, bar.maxY), pt(frame.maxX + 4, frame.maxY),
                             pt(frame.minX - 4, frame.maxY)])
            c.fill(beam, with: verticalFade(lampLight, [0.28, 0.05, 0], bar.maxY, frame.maxY))
            c.fill(rounded(bar.insetBy(dx: 2, dy: 1.35).offsetBy(dx: 0, dy: 1.6), 0.45), with: solid(lampLight))
            glow(&c, pt(frame.midX, bar.maxY), 13, lampLight, 0.14)
        }
    }

    /// Screen-printed sunset: concentric sun, cut paper hills, and gold contour lines.
    private func drawAbstract(_ art: inout GraphicsContext, _ frame: CGRect) {
        let paper = PreviewRGB(0.98, 0.91, 0.78)
        let ink = p.blue.mix(PreviewRGB(0.03, 0.11, 0.22), 0.65)
        art.fill(Path(frame), with: vertical([paper, p.yellow], frame.minY, frame.maxY))
        let sun = pt(frame.midX + 6, frame.minY + 16)
        for i in 0..<4 {
            art.stroke(circle(sun, 11.5 + Double(i) * 1.6), with: solid(p.red, 0.65), lineWidth: 0.45)
        }
        art.fill(circle(sun, 10), with: vertical([p.red, p.red.mix(p.yellow, 0.6)], sun.y - 10, sun.y + 10))
        for (i, tone) in [p.magenta.mix(ink, 0.26), p.blue, p.cyan.mix(ink, 0.4), ink].enumerated() {
            let hill = ridge(frame, height: 18 - Double(i) * 4, roll: 4.2, wave: 5, phase: Double(i) * 2.4)
            art.fill(hill, with: solid(tone))
            art.stroke(hill, with: solid(paper, 0.9), lineWidth: 0.6)
            art.stroke(hill.offsetBy(dx: 0, dy: 1.8), with: solid(paper, 0.52), lineWidth: 0.4)
        }
        for (x, y) in [(6.0, 9.0), (13.0, 7.0), (11.0, 13.0)] {
            let at = pt(frame.minX + x, frame.minY + y)
            var bird = Path()
            bird.move(to: pt(at.x - 2.5, at.y - 1))
            bird.addQuadCurve(to: at, control: pt(at.x - 1, at.y - 1.4))
            bird.addQuadCurve(to: pt(at.x + 2.5, at.y - 1), control: pt(at.x + 1, at.y - 1.4))
            art.stroke(bird, with: solid(ink), lineWidth: 0.65)
        }
    }

    private func drawGreatWave(_ art: inout GraphicsContext, _ frame: CGRect) {
        art.fill(Path(frame), with: vertical([PreviewRGB(0.95, 0.9, 0.78), PreviewRGB(0.89, 0.82, 0.67)], frame.minY, frame.maxY))
        art.fill(circle(CGPoint(x: frame.maxX - 12, y: frame.minY + 11), 5), with: solid(PreviewRGB(0.82, 0.3, 0.24).mix(p.red, 0.3)))
        // The far mountain under its cap of snow.
        let peak = CGPoint(x: frame.maxX - 13, y: frame.maxY - 19)
        art.fill(poly([peak, CGPoint(x: peak.x + 10, y: frame.maxY - 7), CGPoint(x: peak.x - 10, y: frame.maxY - 7)]), with: solid(PreviewRGB(0.32, 0.38, 0.5)))
        art.fill(poly([peak, CGPoint(x: peak.x + 3, y: peak.y + 3.6), CGPoint(x: peak.x + 0.8, y: peak.y + 2.8),
                       CGPoint(x: peak.x - 0.8, y: peak.y + 4), CGPoint(x: peak.x - 3, y: peak.y + 3.6)]), with: .color(.white))
        let ink = PreviewRGB(0.1, 0.2, 0.4).mix(p.blue, 0.2)
        var swell = Path()
        swell.move(to: CGPoint(x: frame.minX, y: frame.maxY))
        swell.addLine(to: CGPoint(x: frame.minX, y: frame.maxY - 10))
        swell.addCurve(to: CGPoint(x: frame.minX + 30, y: frame.minY + 8), control1: CGPoint(x: frame.minX + 8, y: frame.minY + 14),
                       control2: CGPoint(x: frame.minX + 18, y: frame.minY + 2))
        swell.addCurve(to: CGPoint(x: frame.minX + 26, y: frame.minY + 20), control1: CGPoint(x: frame.minX + 40, y: frame.minY + 12),
                       control2: CGPoint(x: frame.minX + 34, y: frame.minY + 22))
        swell.addCurve(to: CGPoint(x: frame.maxX, y: frame.maxY - 6), control1: CGPoint(x: frame.minX + 30, y: frame.maxY - 4),
                       control2: CGPoint(x: frame.maxX - 10, y: frame.maxY - 12))
        swell.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
        swell.closeSubpath()
        art.fill(swell, with: vertical([ink.mix(.white, 0.12), ink.mix(.black, 0.2)], frame.minY + 6, frame.maxY))
        // The water's grain, following the curl.
        var water = art
        water.clip(to: swell)
        var grain = Path()
        for band in 0..<4 {
            let inset = 4 + Double(band) * 4
            grain.move(to: CGPoint(x: frame.minX, y: frame.maxY - 6 + Double(band) * 2))
            grain.addCurve(to: CGPoint(x: frame.minX + 27 - inset * 0.5, y: frame.minY + 10 + inset), control1: CGPoint(x: frame.minX + 8, y: frame.minY + 18 + inset),
                           control2: CGPoint(x: frame.minX + 17, y: frame.minY + 6 + inset))
        }
        water.stroke(grain, with: solid(PreviewRGB(0.62, 0.74, 0.86), 0.6), lineWidth: 0.7)
        // Foam breaking into claws and spray.
        var foam = Path()
        for index in 0..<8 {
            let t = Double(index) / 7
            foam.addPath(circle(CGPoint(x: frame.minX + 19 + t * 14, y: frame.minY + 7.5 + sin(t * .pi) * -2.5 + t * 4), 1.7 - t * 0.5))
        }
        for (dx, dy) in [(37.0, 6.0), (40.0, 10.0), (36.0, 15.0), (42.0, 15.0), (33.0, 4.0)] {
            foam.addPath(circle(CGPoint(x: frame.minX + dx, y: frame.minY + dy), 0.7))
        }
        art.fill(foam, with: solid(PreviewRGB(0.99, 0.98, 0.94)))
    }

    private func drawCodePoster(_ art: inout GraphicsContext, _ frame: CGRect) {
        switch room.feature {
        case .github, .gitlab: return drawGitPoster(&art, frame)
        case .xcode: return drawBlueprint(&art, frame)
        default: break
        }
        let base = p.background.mix(.black, p.isLight ? 0.75 : 0.35)
        art.fill(Path(frame), with: vertical([base.mix(.white, 0.05), base], frame.minY, frame.maxY))
        var grid = Path()
        for i in 0..<10 {
            let x = frame.minX + Double(i) * 6
            grid.move(to: pt(x, frame.minY))
            grid.addLine(to: pt(x, frame.maxY))
            let y = frame.minY + Double(i) * 6
            grid.move(to: pt(frame.minX, y))
            grid.addLine(to: pt(frame.maxX, y))
        }
        art.stroke(grid, with: solid(p.cyan, 0.22), lineWidth: 0.35)
        glow(&art, pt(frame.midX, frame.midY - 6), 18, p.blue, 0.28)
        label(&art, "</>", at: CGPoint(x: frame.midX, y: frame.minY + 14), size: 16, weight: .heavy, color: p.cyan.mix(.white, 0.36), design: .monospaced)
        for (index, color) in [p.green, p.magenta, p.yellow].enumerated() {
            let y = frame.minY + 25 + Double(index) * 4.5
            art.fill(rounded(CGRect(x: frame.minX + 5, y: y, width: 2.4, height: 2), 1), with: solid(p.foreground, 0.3))
            art.fill(rounded(CGRect(x: frame.minX + 10 + Double(index % 2) * 3, y: y, width: [28, 20, 31][index], height: 2), 1), with: solid(color))
        }
    }

    private func drawMoonlight(_ art: inout GraphicsContext, _ frame: CGRect) {
        art.fill(Path(frame), with: vertical([PreviewRGB(0.08, 0.06, 0.16).mix(p.magenta, 0.12), PreviewRGB(0.24, 0.14, 0.34).mix(p.magenta, 0.2)],
                                             frame.minY, frame.maxY))
        let moon = CGPoint(x: frame.midX + 6, y: frame.midY - 4)
        let cream = PreviewRGB(0.98, 0.94, 0.8)
        art.fill(circle(moon, 20), with: .radialGradient(Gradient(colors: [cream.color(0.3), cream.color(0)]), center: moon, startRadius: 9, endRadius: 20))
        art.fill(circle(moon, 11), with: .radialGradient(Gradient(colors: [cream.color(), cream.mix(PreviewRGB(0.8, 0.72, 0.6), 0.5).color()]),
                                                         center: CGPoint(x: moon.x - 3, y: moon.y - 3), startRadius: 2, endRadius: 15))
        for (dx, dy, radius) in [(-4.0, -3.0, 2.2), (3.0, 2.0, 1.6), (-1.0, 5.0, 1.2), (5.0, -4.0, 0.9)] {
            art.fill(circle(CGPoint(x: moon.x + dx, y: moon.y + dy), radius), with: solid(PreviewRGB(0.8, 0.74, 0.62), 0.45))
        }
        // A bare hill and its tree.
        let dark = PreviewRGB(0.05, 0.04, 0.08)
        var hill = Path()
        hill.move(to: CGPoint(x: frame.minX, y: frame.maxY))
        hill.addLine(to: CGPoint(x: frame.minX, y: frame.maxY - 5))
        hill.addQuadCurve(to: CGPoint(x: frame.maxX, y: frame.maxY - 3), control: CGPoint(x: frame.minX + 16, y: frame.maxY - 13))
        hill.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
        hill.closeSubpath()
        art.fill(hill, with: solid(dark))
        var tree = Path()
        let root = CGPoint(x: frame.minX + 13, y: frame.maxY - 8)
        tree.move(to: root)
        tree.addQuadCurve(to: CGPoint(x: root.x + 1, y: root.y - 11), control: CGPoint(x: root.x - 1.5, y: root.y - 6))
        for (from, dx, dy) in [(0.45, -5.0, -4.0), (0.6, 5.0, -4.5), (0.85, -3.5, -5.0), (1.0, 3.0, -4.0)] {
            let knot = CGPoint(x: root.x + from, y: root.y - 11 * from)
            tree.move(to: knot)
            tree.addQuadCurve(to: CGPoint(x: knot.x + dx, y: knot.y + dy), control: CGPoint(x: knot.x + dx * 0.7, y: knot.y + dy * 0.2))
        }
        art.stroke(tree, with: solid(dark), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        for (index, spot) in [CGPoint(x: frame.minX + 11, y: frame.minY + 10), CGPoint(x: frame.minX + 22, y: frame.midY + 3),
                              CGPoint(x: frame.maxX - 9, y: frame.maxY - 12)].enumerated() {
            bat(&art, spot, 3.2 - Double(index) * 0.5)
        }
    }

    private func drawFlowers(_ art: inout GraphicsContext, _ frame: CGRect) {
        art.fill(Path(frame), with: solid(PreviewRGB(0.97, 0.94, 0.9)))
        art.fill(Path(CGRect(x: frame.minX, y: frame.maxY - 7, width: frame.width, height: 7)), with: solid(PreviewRGB(0.9, 0.84, 0.76)))
        drawBouquet(&art, frame)
    }

    func drawBouquet(_ art: inout GraphicsContext, _ frame: CGRect) {
        let mouth = CGPoint(x: frame.midX, y: frame.maxY - 13)
        for (index, x) in [frame.minX + 15, frame.midX + 1, frame.maxX - 14].enumerated() {
            let top = CGPoint(x: x, y: frame.minY + 11 + Double(index % 2) * 5)
            var stem = Path()
            stem.move(to: mouth)
            stem.addQuadCurve(to: top, control: CGPoint(x: x, y: frame.maxY - 16))
            art.stroke(stem, with: solid(p.green.mix(.black, 0.25)), lineWidth: 1)
            let leaf = CGPoint(x: (mouth.x + top.x) / 2 + (index == 1 ? 2.5 : 0), y: (mouth.y + top.y) / 2 + 2)
            var blade = art
            blade.translateBy(x: leaf.x, y: leaf.y)
            blade.rotate(by: .degrees(index == 0 ? -50 : 40))
            blade.fill(Path(ellipseIn: CGRect(x: -1.3, y: -3.6, width: 2.6, height: 5.4)), with: solid(p.green.mix(.black, 0.1)))
            let petal = [p.magenta, p.red, p.yellow][index]
            for step in 0..<6 {
                let a = Double(step) * .pi / 3 + Double(index)
                art.fill(circle(CGPoint(x: top.x + cos(a) * 3.1, y: top.y + sin(a) * 3.1), 2.5),
                         with: solid(petal.mix(.white, step.isMultiple(of: 2) ? 0.18 : 0.04)))
            }
            art.fill(circle(top, 1.7), with: solid(p.yellow.mix(PreviewRGB(0.6, 0.35, 0.1), 0.35)))
        }
        // A glazed vase with the window in it.
        var vase = Path()
        vase.move(to: CGPoint(x: mouth.x - 3, y: mouth.y))
        vase.addLine(to: CGPoint(x: mouth.x + 3, y: mouth.y))
        vase.addCurve(to: CGPoint(x: mouth.x + 4, y: frame.maxY - 3), control1: CGPoint(x: mouth.x + 3, y: mouth.y + 3), control2: CGPoint(x: mouth.x + 7.5, y: mouth.y + 5))
        vase.addLine(to: CGPoint(x: mouth.x - 4, y: frame.maxY - 3))
        vase.addCurve(to: CGPoint(x: mouth.x - 3, y: mouth.y), control1: CGPoint(x: mouth.x - 7.5, y: mouth.y + 5), control2: CGPoint(x: mouth.x - 3, y: mouth.y + 3))
        art.fill(Path(ellipseIn: CGRect(x: mouth.x - 8, y: frame.maxY - 4.2, width: 18, height: 2.6)), with: .color(.black.opacity(0.14)))
        art.fill(vase, with: horizontal([p.blue.mix(.white, 0.2), p.blue, p.blue.mix(.black, 0.25)], mouth.x - 6, mouth.x + 6))
        art.fill(rounded(CGRect(x: mouth.x - 3.6, y: mouth.y + 3, width: 1.1, height: 4), 0.5), with: .color(.white.opacity(0.5)))
    }

    private func drawChalkboard(_ art: inout GraphicsContext, _ frame: CGRect) {
        art.fill(Path(frame), with: vertical([PreviewRGB(0.16, 0.27, 0.22), PreviewRGB(0.12, 0.21, 0.18)], frame.minY, frame.maxY))
        // Where the eraser has been.
        softEllipse(&art, CGRect(x: frame.minX + 24, y: frame.minY + 3, width: 26, height: 13), .white, 0.08)
        softEllipse(&art, CGRect(x: frame.minX + 2, y: frame.midY, width: 22, height: 12), .white, 0.05)
        let chalk = PreviewRGB(0.93, 0.93, 0.89)
        label(&art, "λx.x", at: CGPoint(x: frame.minX + 17, y: frame.minY + 11), size: 9, weight: .regular, color: chalk, design: .serif)
        var marks = Path()
        marks.move(to: CGPoint(x: frame.minX + 6, y: frame.maxY - 12))
        for step in 0..<5 {
            let x = frame.minX + 6 + Double(step + 1) * 5
            marks.addQuadCurve(to: CGPoint(x: x, y: frame.maxY - 12), control: CGPoint(x: x - 2.5, y: frame.maxY - (step.isMultiple(of: 2) ? 18 : 7)))
        }
        // A little plot: axes and a rising curve.
        let origin = CGPoint(x: frame.maxX - 17, y: frame.maxY - 8)
        marks.move(to: CGPoint(x: origin.x, y: origin.y - 15))
        marks.addLine(to: origin)
        marks.addLine(to: CGPoint(x: origin.x + 13, y: origin.y))
        marks.move(to: CGPoint(x: origin.x + 1, y: origin.y - 1))
        marks.addQuadCurve(to: CGPoint(x: origin.x + 12, y: origin.y - 13), control: CGPoint(x: origin.x + 10, y: origin.y - 2))
        art.stroke(marks, with: solid(chalk, 0.8), style: StrokeStyle(lineWidth: 0.7, lineCap: .round, lineJoin: .round))
        // Chalk tray, a stick of chalk, and the eraser.
        art.fill(Path(CGRect(x: frame.minX, y: frame.maxY - 3, width: frame.width, height: 3)), with: vertical([p.wood.mix(.white, 0.18), p.wood], frame.maxY - 3, frame.maxY))
        art.fill(rounded(CGRect(x: frame.minX + 8, y: frame.maxY - 4, width: 5, height: 1.2), 0.5), with: solid(chalk))
        art.fill(rounded(CGRect(x: frame.maxX - 16, y: frame.maxY - 5.4, width: 8, height: 2.6), 0.6), with: solid(PreviewRGB(0.2, 0.2, 0.24)))
        art.fill(Path(CGRect(x: frame.maxX - 16, y: frame.maxY - 3.8, width: 8, height: 1)), with: solid(PreviewRGB(0.78, 0.76, 0.7)))
    }

    private func drawRainbow(_ art: inout GraphicsContext, _ frame: CGRect) {
        art.fill(Path(frame), with: vertical([PreviewRGB(0.93, 0.96, 0.99), PreviewRGB(0.99, 0.98, 0.95)], frame.minY, frame.maxY))
        for i in 0..<12 {
            let center = pt(frame.minX + hash(i, 1) * frame.width, frame.minY + hash(i, 2) * 13)
            art.fill(spark(at: center, size: 1.2 + hash(i) * 1.6), with: solid(p.yellow))
        }
        let foot = CGPoint(x: frame.midX, y: frame.maxY - 5)
        for (index, color) in [p.red, p.yellow, p.green, p.cyan, p.blue, p.magenta].enumerated() {
            var band = Path()
            band.addArc(center: foot, radius: 21 - Double(index) * 3, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            art.stroke(band, with: solid(color), lineWidth: 3.1)
        }
        // A cloud at each foot.
        for side in [-1.0, 1.0] {
            var puff = Path()
            let at = CGPoint(x: foot.x + side * 13.5, y: foot.y)
            puff.addEllipse(in: CGRect(x: at.x - 9, y: at.y - 3, width: 18, height: 7))
            puff.addEllipse(in: CGRect(x: at.x - 5.5, y: at.y - 7, width: 8, height: 8))
            puff.addEllipse(in: CGRect(x: at.x - 0.5, y: at.y - 5.6, width: 6.4, height: 6.4))
            art.fill(puff, with: vertical([.white, PreviewRGB(0.86, 0.9, 0.96)], at.y - 7, at.y + 4))
        }
    }

    /// A framed root shell: `#` is root's prompt.
    private func drawPromptPoster(_ art: inout GraphicsContext, _ frame: CGRect) {
        art.fill(Path(frame), with: solid(p.background.mix(.black, p.isLight ? 0.82 : 0.4)))
        art.fill(Path(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 6)), with: solid(PreviewRGB(0.22, 0.22, 0.25)))
        for (index, color) in [PreviewRGB(1, 0.37, 0.34), PreviewRGB(1, 0.74, 0.18), PreviewRGB(0.16, 0.78, 0.25)].enumerated() {
            art.fill(circle(CGPoint(x: frame.minX + 4 + Double(index) * 4, y: frame.minY + 3), 1.2), with: solid(color))
        }
        let text = p.isLight ? PreviewRGB(0.85, 0.88, 0.9) : p.foreground
        let lines: [(String, PreviewRGB)] = [("~ # whoami", text), ("root", p.green), ("~ #", text)]
        for (index, line) in lines.enumerated() {
            label(&art, line.0, at: CGPoint(x: frame.minX + 4, y: frame.minY + 13 + Double(index) * 8.5),
                  size: 6.2, weight: .semibold, color: line.1, design: .monospaced, anchor: .leading)
        }
        if reduceMotion || fract(time / 1.1) < 0.55 {
            art.fill(Path(CGRect(x: frame.minX + 18.5, y: frame.minY + 26.5, width: 3.4, height: 6)), with: solid(p.cursor))
        }
    }

    // MARK: Lit

    /// Clear acrylic on four standoffs, for a neon sign to sit on.
    private func drawSignPlate(_ c: inout GraphicsContext, _ plate: CGRect, tint: Double) {
        wallShadow(&c, plate, radius: 3, opacity: night ? 0.3 : 0.14)
        c.fill(rounded(plate, 3), with: solid(night ? .black : .white, tint))
        c.stroke(rounded(plate.insetBy(dx: 0.2, dy: 0.2), 2.8), with: .color(.white.opacity(night ? 0.16 : 0.8)), lineWidth: 0.4)
        for corner in [CGPoint(x: plate.minX + 2.6, y: plate.minY + 2.6), CGPoint(x: plate.maxX - 2.6, y: plate.minY + 2.6),
                       CGPoint(x: plate.minX + 2.6, y: plate.maxY - 2.6), CGPoint(x: plate.maxX - 2.6, y: plate.maxY - 2.6)] {
            c.fill(circle(corner, 0.9), with: solid(PreviewRGB(0.74, 0.76, 0.8).mix(.black, night ? 0.35 : 0)))
            c.fill(circle(CGPoint(x: corner.x - 0.25, y: corner.y - 0.25), 0.3), with: .color(.white.opacity(0.7)))
        }
        // Its lead runs down behind the furniture.
        var lead = Path()
        lead.move(to: CGPoint(x: plate.minX + 7, y: plate.maxY))
        lead.addCurve(to: CGPoint(x: plate.minX + 4, y: Self.wainscotTop - 0.6), control1: CGPoint(x: plate.minX + 7, y: plate.maxY + 8),
                      control2: CGPoint(x: plate.minX + 3, y: plate.maxY + 10))
        c.stroke(lead, with: solid(p.foreground.mix(p.background, 0.45), 0.7), lineWidth: 0.45)
    }

    /// Glass tubing: a wide soft bloom, a tight one, then the hot core.
    private func drawTube(_ c: inout GraphicsContext, _ path: Path, color: PreviewRGB, strength: Double, width: Double) {
        c.drawLayer { layer in
            layer.addFilter(.blur(radius: 3))
            layer.stroke(path, with: solid(color, 0.85 * strength), style: StrokeStyle(lineWidth: width * 2.6, lineCap: .round, lineJoin: .round))
        }
        c.stroke(path, with: solid(color.mix(.white, 0.25), 0.9 * strength), style: StrokeStyle(lineWidth: width * 1.5, lineCap: .round, lineJoin: .round))
        c.stroke(path, with: solid(color.mix(.white, 0.8), strength), style: StrokeStyle(lineWidth: width * 0.75, lineCap: .round, lineJoin: .round))
    }

    private func drawNeon(_ c: inout GraphicsContext, _ frame: CGRect) {
        let flicker = reduceMotion ? 1 : (fract(time / 4.7) < 0.03 ? 0.4 : 1)
        drawSignPlate(&c, frame.insetBy(dx: -3, dy: -4), tint: night ? 0.22 : 0.3)
        spill(&c, CGPoint(x: frame.midX + 6, y: frame.midY), 44, p.magenta, 0.26 * flicker)
        spill(&c, CGPoint(x: frame.minX + 10, y: frame.midY), 26, p.yellow, 0.2 * flicker)
        // A lightning bolt beside a sine squiggle.
        var bolt = Path()
        bolt.move(to: CGPoint(x: frame.minX + 14, y: frame.minY + 2))
        bolt.addLine(to: CGPoint(x: frame.minX + 6, y: frame.midY + 2))
        bolt.addLine(to: CGPoint(x: frame.minX + 14, y: frame.midY + 2))
        bolt.addLine(to: CGPoint(x: frame.minX + 8, y: frame.maxY))
        var squiggle = Path()
        squiggle.move(to: CGPoint(x: frame.minX + 22, y: frame.midY))
        for step in 0..<4 {
            let x = frame.minX + 22 + Double(step + 1) * 7
            squiggle.addQuadCurve(to: CGPoint(x: x, y: frame.midY), control: CGPoint(x: x - 3.5, y: frame.midY + (step.isMultiple(of: 2) ? -9 : 9)))
        }
        drawTube(&c, bolt, color: p.yellow, strength: flicker, width: 1.6)
        drawTube(&c, squiggle, color: p.magenta, strength: flicker, width: 1.6)
    }

    /// The rootshell mark as a neon tube on the wall.
    private func drawHashNeon(_ c: inout GraphicsContext, center: CGPoint) {
        let tube = p.cursor.mix(p.cyan, 0.3)
        let flicker = reduceMotion ? 1 : (fract(time / 6.3) < 0.025 ? 0.35 : 0.92 + 0.08 * sin(time * 9))
        drawSignPlate(&c, CGRect(x: center.x - 22, y: center.y - 20, width: 44, height: 40), tint: night ? 0.3 : 0.1)
        spill(&c, center, 42, tube, 0.3 * flicker)
        drawTube(&c, hashPath(center: center, size: 30), color: tube, strength: flicker, width: 2)
    }

    /// A BCD binary clock reading the local time: columns for the tens and ones
    /// of hours, minutes, and seconds, least significant bit at the bottom.
    private func drawBinaryClock(_ c: inout GraphicsContext, frame: CGRect) {
        let panel = frame.insetBy(dx: -2, dy: 0)
        wallShadow(&c, panel, radius: 3, opacity: night ? 0.5 : 0.32)
        c.fill(rounded(panel, 3), with: vertical([PreviewRGB(0.13, 0.13, 0.16), PreviewRGB(0.07, 0.07, 0.09)], panel.minY, panel.maxY))
        c.stroke(rounded(panel.insetBy(dx: 0.6, dy: 0.6), 2.6), with: solid(p.trim.mix(.white, 0.15), 0.6), lineWidth: 0.8)
        c.fill(rounded(CGRect(x: panel.minX + 3, y: panel.minY + 1.2, width: panel.width - 6, height: 0.5), 0.25), with: .color(.white.opacity(0.18)))

        let now = Calendar.current.dateComponents([.hour, .minute, .second], from: Date(timeIntervalSinceReferenceDate: time))
        let hour = now.hour ?? 0, minute = now.minute ?? 0, second = reduceMotion ? 0 : (now.second ?? 0)
        let digits = [hour / 10, hour % 10, minute / 10, minute % 10, second / 10, second % 10]
        let rows = [2, 4, 3, 4, 3, 4]
        // The cursor color, unless it is too gray or dark to read as a lit LED.
        let cursor = p.cursor
        let chroma = max(cursor.r, cursor.g, cursor.b) - min(cursor.r, cursor.g, cursor.b)
        let led = chroma > 0.2 && cursor.luminance > 0.25 ? cursor : p.green
        let pitch = 6.6, radius = 2.1
        let groupGap = 2.4
        let width = pitch * 5 + groupGap * 2
        let left = panel.midX - width / 2
        let bottom = panel.maxY - 9
        var lit = Path(), dark = Path()
        for (column, digit) in digits.enumerated() {
            let x = left + Double(column) * pitch + Double(column / 2) * groupGap
            for bit in 0..<rows[column] {
                let dot = circle(CGPoint(x: x, y: bottom - Double(bit) * pitch), radius)
                if digit >> bit & 1 == 1 { lit.addPath(dot) } else { dark.addPath(dot) }
            }
        }
        c.fill(dark, with: solid(led.mix(.black, 0.78)))
        c.drawLayer { layer in
            layer.addFilter(.blur(radius: 2))
            layer.fill(lit, with: solid(led, 0.8))
        }
        c.fill(lit, with: solid(led.mix(.white, 0.35)))
        for (index, unit) in ["H", "M", "S"].enumerated() {
            let x = left + pitch * (Double(index) * 2 + 0.5) + Double(index) * groupGap
            label(&c, unit, at: CGPoint(x: x, y: panel.maxY - 3.6), size: 3.6, weight: .bold,
                  color: PreviewRGB(0.6, 0.62, 0.66), design: .monospaced)
        }
    }

    // MARK: Shapes

    /// A slanted `#`, two rails and two rungs.
    func hashPath(center: CGPoint, size: Double) -> Path {
        let h = size / 2, slant = size * 0.12
        var path = Path()
        for dx in [-0.2, 0.2] {
            path.move(to: CGPoint(x: center.x + dx * size + slant, y: center.y - h))
            path.addLine(to: CGPoint(x: center.x + dx * size - slant, y: center.y + h))
        }
        for dy in [-0.2, 0.2] {
            path.move(to: CGPoint(x: center.x - h, y: center.y + dy * size))
            path.addLine(to: CGPoint(x: center.x + h, y: center.y + dy * size))
        }
        return path
    }

    func bat(_ c: inout GraphicsContext, _ center: CGPoint, _ size: Double) {
        let flap = reduceMotion ? 0 : sin(time * 9 + center.x) * 0.35
        var wing = Path()
        wing.move(to: center)
        wing.addQuadCurve(to: CGPoint(x: center.x - size * 2, y: center.y - size * (0.6 + flap)), control: CGPoint(x: center.x - size, y: center.y - size))
        wing.addQuadCurve(to: CGPoint(x: center.x - size * 0.8, y: center.y + size * 0.2), control: CGPoint(x: center.x - size * 1.5, y: center.y + size * 0.3))
        wing.addLine(to: center)
        wing.addQuadCurve(to: CGPoint(x: center.x + size * 2, y: center.y - size * (0.6 + flap)), control: CGPoint(x: center.x + size, y: center.y - size))
        wing.addQuadCurve(to: CGPoint(x: center.x + size * 0.8, y: center.y + size * 0.2), control: CGPoint(x: center.x + size * 1.5, y: center.y + size * 0.3))
        wing.closeSubpath()
        c.fill(wing, with: solid(PreviewRGB(0.05, 0.04, 0.08)))
    }
}
