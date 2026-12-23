//
//  ThemeRoomPainter+Companions.swift
//  rootshell
//
//  The animal keeping the room company.
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawCompanion(_ c: inout GraphicsContext) {
        let x = 270.0, ground = 120.0
        let beat = fract(time / 5.7)
        let blink = !reduceMotion && (beat < 0.022 || (beat > 0.54 && beat < 0.565) || (beat > 0.59 && beat < 0.604))
        switch room.companion {
        case .none: return
        case .cat:
            // Drawn larger than life; this brings the ears to 18 inches beside the sofa.
            var cat = c
            cat.translateBy(x: x, y: ground)
            cat.scaleBy(x: 0.7, y: 0.7)
            cat.translateBy(x: -x, y: -ground)
            drawCat(&cat, x: x, ground: ground, blink: blink)
        case .owl: drawOwl(&c, x: x, ground: ground, blink: blink)
        case .fishbowl: drawFishbowl(&c, x: x, ground: ground)
        case .dog:
            guard let portrait = state.portrait else { return }
            // The old companion's habits: a steady wag, a slow tilt of the head, panting, and a blink now and then.
            let pose = reduceMotion ? RetrieverPortrait.Pose() : RetrieverPortrait.Pose(wag: -3 + 9 * sin(time * 5), tilt: 2.4 * sin(time * 0.8), pant: 0.5 + 0.5 * sin(time * 9), blink: fract(time / 3.7) < 0.04)
            // Sitting, a female golden comes just short of the top of the sofa.
            let height = 42 * (reduceMotion ? 1 : 1 + 0.006 * sin(time * 1.7)), width = height * RetrieverPortrait.size.width / RetrieverPortrait.size.height
            portrait.draw(&c, in: CGRect(x: x - width * 0.42, y: ground - height + 0.6, width: width, height: height), pose: pose)
        case .fox: drawFox(&c, x: x, ground: ground, blink: blink)
        }
    }

    /// A tabby sitting up, tail curled behind.
    private func drawCat(_ c: inout GraphicsContext, x: Double, ground: Double, blink: Bool) {
        let fur = p.isLight ? p.foreground.mix(p.background, 0.15) : PreviewRGB(0.95, 0.65, 0.35).mix(p.yellow, 0.3)
        let stripe = fur.mix(.black, 0.3), cream = fur.mix(.white, 0.5)
        let wag = reduceMotion ? 0 : sin(time * 1.6) * 5

        // Ringed tail with a dark tip.
        var tail = Path()
        tail.move(to: pt(x + 6, ground - 2))
        tail.addCurve(to: pt(x + 14 + wag * 0.3, ground - 20), control1: pt(x + 16, ground), control2: pt(x + 12 + wag, ground - 10))
        c.stroke(tail, with: solid(fur.mix(.black, 0.1)), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
        for ring in [0.42, 0.6] {
            c.stroke(tail.trimmedPath(from: ring, to: ring + 0.07), with: solid(stripe), lineWidth: 3.2)
        }
        c.stroke(tail.trimmedPath(from: 0.8, to: 1), with: solid(stripe), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))

        let body = CGRect(x: x - 8.5, y: ground - 17.6, width: 17, height: 18.4)
        c.fill(Path(ellipseIn: body), with: .linearGradient(
            Gradient(colors: [fur.mix(.white, 0.12).color(), fur.color(), fur.mix(.black, 0.24).color()]),
            startPoint: pt(body.minX, body.minY), endPoint: pt(body.maxX, body.maxY)))
        c.fill(Path(ellipseIn: CGRect(x: x + 0.4, y: ground - 9.6, width: 9.2, height: 9.8)), with: solid(fur.mix(.black, 0.1)))
        var bars = Path()
        for bar in 0..<3 {
            let y = ground - 14.4 + Double(bar) * 2.5
            bars.move(to: pt(x + 4.4 + Double(bar) * 0.5, y))
            bars.addQuadCurve(to: pt(x + 8 - Double(bar) * 0.1, y + 1.8), control: pt(x + 6.8, y + 0.2))
        }
        c.stroke(bars, with: solid(stripe, 0.7), style: StrokeStyle(lineWidth: 0.8, lineCap: .round))
        c.fill(Path(ellipseIn: CGRect(x: x - 3.7, y: ground - 15.2, width: 7.4, height: 10.4)), with: solid(cream, 0.85))
        for paw in [x - 4.7, x + 0.3] {
            c.fill(rounded(CGRect(x: paw, y: ground - 8, width: 3.9, height: 8), 1.8), with: vertical([fur, fur.mix(.black, 0.14)], ground - 8, ground))
            c.fill(Path(ellipseIn: CGRect(x: paw - 0.5, y: ground - 2.9, width: 4.9, height: 3.1)), with: solid(cream))
        }

        softEllipse(&c, CGRect(x: x - 7, y: ground - 20, width: 15, height: 10), .black, 0.38)
        let collar = p.red.mix(PreviewRGB(0.86, 0.16, 0.19), 0.46)
        c.fill(rounded(CGRect(x: x - 6, y: ground - 16, width: 12, height: 2.7), 1.35), with: solid(collar))
        c.fill(circle(pt(x, ground - 12.6), 1.55), with: vertical([lampLight, brass], ground - 14, ground - 11))
        c.fill(circle(pt(x, ground - 12.3), 0.5), with: solid(.black, 0.5))
        let head = pt(x, ground - 23)
        // Tilt from the neck and perk up when the lights ripple past.
        let idle = reduceMotion ? 0 : 5 * sin(time * 0.95) * pow(sin(time * 0.37), 4)
        var face = c
        face.translateBy(x: head.x, y: head.y)
        face.scaleBy(x: 1.28, y: 1.22)
        face.translateBy(x: -head.x, y: -head.y)
        pivot(&face, at: pt(x, head.y + 5), degrees: idle + 10 * impulse(at: petX))
        for side in [-1.0, 1.0] {
            face.fill(poly([pt(x + side * 2, head.y - 4), pt(x + side * 6.6, head.y - 9.8), pt(x + side * 7.3, head.y - 1)]), with: solid(fur))
            face.fill(poly([pt(x + side * 3.7, head.y - 4.6), pt(x + side * 6.1, head.y - 8), pt(x + side * 6.3, head.y - 3.2)]),
                   with: solid(PreviewRGB(1, 0.72, 0.72).mix(fur, 0.3)))
        }
        face.fill(Path(ellipseIn: CGRect(x: head.x - 7.8, y: head.y - 6.2, width: 15.6, height: 12.6)), with: vertical([fur.mix(.white, 0.12), fur], head.y - 6.2, head.y + 6.4))
        let cheeks = CGRect(x: head.x - 7.8, y: head.y - 6.2, width: 15.6, height: 12.6)
        volume(&face, Path(ellipseIn: cheeks), in: cheeks, highlight: 0.36, shadow: 0.32)
        for side in [-1.0, 1.0] {
            face.fill(Path(ellipseIn: CGRect(x: head.x + side * 5 - 1.4, y: head.y + 1.35, width: 2.8, height: 1.3)),
                      with: solid(p.red, 0.5))
        }
        face.fill(Path(ellipseIn: CGRect(x: head.x - 3.7, y: head.y + 0.3, width: 7.4, height: 5.4)), with: solid(cream, 0.9))
        var marks = Path()
        for dx in [-1.9, 0.0, 1.9] {
            marks.move(to: pt(head.x + dx, head.y - 5.7))
            marks.addLine(to: pt(head.x + dx * 0.75, head.y - 3.5))
        }
        for side in [-1.0, 1.0] {
            marks.move(to: pt(head.x + side * 7.2, head.y + 0.6))
            marks.addLine(to: pt(head.x + side * 5.2, head.y + 1.2))
        }
        face.stroke(marks, with: solid(stripe, 0.75), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
        for side in [-1.0, 1.0] {
            drawEye(&face, at: pt(head.x + side * 3.1, head.y - 0.7), radius: 1.85, iris: p.green.mix(.white, 0.15), blink: blink, slit: true)
        }
        face.fill(poly([pt(head.x - 0.95, head.y + 1.5), pt(head.x + 0.95, head.y + 1.5), pt(head.x, head.y + 2.7)]), with: solid(PreviewRGB(1, 0.58, 0.64)))
        var mouth = Path(), whiskers = Path()
        for side in [-1.0, 1.0] {
            mouth.move(to: pt(head.x, head.y + 2.7))
            mouth.addQuadCurve(to: pt(head.x + side * 1.7, head.y + 3.6), control: pt(head.x + side * 0.4, head.y + 4.1))
            for lift in [-1.0, 1.0] {
                whiskers.move(to: pt(head.x + side * 2.8, head.y + 2.8 + lift * 0.3))
                whiskers.addLine(to: pt(head.x + side * 9, head.y + 2.2 + lift * 1.3))
            }
        }
        face.stroke(mouth, with: solid(stripe.mix(.black, 0.4), 0.8), style: StrokeStyle(lineWidth: 0.4, lineCap: .round))
        face.stroke(whiskers, with: solid(p.isLight ? .black : .white, p.isLight ? 0.3 : 0.65), lineWidth: 0.3)
    }

    /// An owl on a turned wooden perch.
    private func drawOwl(_ c: inout GraphicsContext, x: Double, ground: Double, blink: Bool) {
        let wood = p.wood
        let turned = [wood.mix(.white, 0.12), wood.mix(.black, 0.42)]
        c.fill(Path(ellipseIn: CGRect(x: x - 7, y: ground - 2.6, width: 14, height: 3.6)), with: horizontal(turned, x - 7, x + 7))
        c.fill(Path(CGRect(x: x - 1, y: ground - 24, width: 2, height: 22.4)), with: horizontal(turned, x - 1, x + 1))
        c.fill(Path(ellipseIn: CGRect(x: x - 2.1, y: ground - 13.4, width: 4.2, height: 3.2)), with: horizontal(turned, x - 2.1, x + 2.1))
        let feathers = PreviewRGB(0.55, 0.42, 0.3).mix(p.yellow, 0.2)
        let amber = PreviewRGB(0.93, 0.63, 0.2)
        let body = CGRect(x: x - 7.6, y: ground - 44.8, width: 15.2, height: 19.6)
        c.fill(poly([pt(x - 2.6, ground - 27), pt(x + 2.6, ground - 27), pt(x + 1.7, ground - 20.8), pt(x - 1.7, ground - 20.8)]), with: solid(feathers.mix(.black, 0.32)))
        c.fill(rounded(CGRect(x: x - 10, y: ground - 26.2, width: 20, height: 2.6), 1.3), with: vertical([wood.mix(.white, 0.22), wood.mix(.black, 0.2)], ground - 26.2, ground - 23.6))

        c.fill(Path(ellipseIn: body), with: horizontal([feathers.mix(.white, 0.12), feathers, feathers.mix(.black, 0.26)], body.minX, body.maxX))
        let belly = CGRect(x: x - 4.7, y: body.minY + 8, width: 9.4, height: 10.8)
        c.fill(Path(ellipseIn: belly), with: solid(feathers.mix(.white, 0.42)))
        var scallops = Path()
        for row in 0..<3 {
            for column in 0..<(3 - row % 2) {
                let sx = x - 2.6 + Double(column) * 2.6 + Double(row % 2) * 1.3, sy = belly.minY + 3.2 + Double(row) * 2.3
                scallops.move(to: pt(sx - 1, sy))
                scallops.addQuadCurve(to: pt(sx + 1, sy), control: pt(sx, sy + 1.5))
            }
        }
        c.stroke(scallops, with: solid(feathers.mix(.black, 0.2), 0.75), style: StrokeStyle(lineWidth: 0.4, lineCap: .round))
        for side in [-1.0, 1.0] {
            var wing = Path()
            wing.move(to: pt(x + side * 5.2, body.minY + 7.6))
            wing.addQuadCurve(to: pt(x + side * 6.2, body.maxY - 1.8), control: pt(x + side * 9.8, body.minY + 13))
            wing.addQuadCurve(to: pt(x + side * 5.2, body.minY + 7.6), control: pt(x + side * 4.2, body.minY + 14))
            c.fill(wing, with: solid(feathers.mix(.black, 0.26)))
            c.fill(poly([pt(x + side * 2.6, body.minY + 2.6), pt(x + side * 6.5, body.minY - 3.2), pt(x + side * 6.9, body.minY + 4.6)]), with: solid(feathers.mix(.black, 0.18)))
        }
        for side in [-1.0, 1.0] {
            let eye = pt(x + side * 3.1, body.minY + 6.4)
            c.fill(circle(eye, 3.8), with: solid(feathers.mix(.white, 0.74)))
            c.stroke(circle(eye, 3.45), with: solid(brass.mix(.black, 0.32)), lineWidth: 0.6)
            drawEye(&c, at: eye, radius: 2.5, iris: PreviewRGB(0.97, 0.7, 0.14), blink: blink)
        }
        c.fill(poly([pt(x - 1.1, body.minY + 8.2), pt(x + 1.1, body.minY + 8.2), pt(x, body.minY + 11.2)]), with: solid(amber))
        var talons = Path()
        for foot in [-2.7, 2.7] {
            for toe in [-1.0, 0.0, 1.0] {
                talons.move(to: pt(x + foot + toe * 0.9, ground - 26.6))
                talons.addLine(to: pt(x + foot + toe * 1.15, ground - 24.6))
            }
        }
        c.stroke(talons, with: solid(amber), style: StrokeStyle(lineWidth: 0.65, lineCap: .round))
    }

    /// A goldfish bowl on a plinth.
    private func drawFishbowl(_ c: inout GraphicsContext, x: Double, ground: Double) {
        let wood = p.wood
        let plinth = CGRect(x: x - 8, y: ground - 19, width: 16, height: 19)
        c.fill(Path(plinth), with: horizontal([wood.mix(.black, 0.08), wood.mix(.black, 0.2), wood.mix(.black, 0.4)], plinth.minX, plinth.maxX))
        c.stroke(Path(plinth.insetBy(dx: 2.6, dy: 3.4)), with: .color(.black.opacity(0.22)), lineWidth: 0.4)
        c.fill(Path(CGRect(x: plinth.minX - 1, y: ground - 1.8, width: plinth.width + 2, height: 1.8)), with: solid(wood.mix(.black, 0.45)))
        c.fill(rounded(CGRect(x: x - 9.6, y: ground - 21, width: 19.2, height: 2.6), 0.8), with: vertical([wood.mix(.white, 0.22), wood.mix(.black, 0.1)], ground - 21, ground - 18.4))

        for i in 0..<5 {
            let x = plinth.minX + 4 + Double(i) * 2
            c.fill(rounded(CGRect(x: x, y: plinth.minY + 4, width: 1, height: 11), 0.5), with: solid(brass, 0.66))
        }
        if night { glow(&c, pt(x, ground - 28), 19, p.cyan, 0.22) }
        let bowl = CGRect(x: x - 11, y: ground - 42.4, width: 22, height: 21.4)
        let open = CGRect(x: bowl.minX - 1, y: bowl.minY + 2.4, width: bowl.width + 2, height: bowl.height)
        var inside = c
        inside.clip(to: Path(ellipseIn: bowl))
        inside.clip(to: Path(open))
        inside.fill(Path(bowl), with: .color(.white.opacity(night ? 0.07 : 0.32)))
        let surface = bowl.minY + 6.4
        let water = p.cyan.mix(p.blue, 0.4)
        inside.fill(Path(CGRect(x: bowl.minX, y: surface, width: bowl.width, height: bowl.height)), with: .linearGradient(
            Gradient(colors: [water.mix(.white, 0.3).color(0.55), water.mix(.black, 0.2).color(0.72)]), startPoint: pt(0, surface), endPoint: pt(0, bowl.maxY)))

        // Gravel, a pebble or two, and weed swaying in the current.
        inside.fill(Path(ellipseIn: CGRect(x: bowl.minX, y: bowl.maxY - 4.6, width: bowl.width, height: 8)), with: solid(PreviewRGB(0.86, 0.76, 0.56).mix(p.yellow, 0.15)))
        for (dx, color) in [(-5.0, p.red), (-1.6, p.foreground.mix(p.background, 0.3)), (2.4, p.magenta), (5.6, p.blue)] {
            inside.fill(circle(pt(x + dx, bowl.maxY - 3.6), 1), with: solid(color.mix(.white, 0.2), 0.85))
        }
        let drift = reduceMotion ? 0 : sin(time * 1.1) * 1.2
        var weed = Path()
        for (dx, height) in [(-6.4, 11.0), (-4.6, 8.0)] {
            weed.move(to: pt(x + dx, bowl.maxY - 3.4))
            weed.addCurve(to: pt(x + dx + drift, bowl.maxY - 3.4 - height), control1: pt(x + dx - 2, bowl.maxY - 3.4 - height * 0.35),
                          control2: pt(x + dx + 2 + drift, bowl.maxY - 3.4 - height * 0.65))
        }
        inside.stroke(weed, with: solid(p.green.mix(.black, 0.15)), style: StrokeStyle(lineWidth: 1, lineCap: .round))

        let swim = reduceMotion ? 0 : sin(time * 0.9) * 5
        let facing: Double = reduceMotion ? 1 : (cos(time * 0.9) > 0 ? 1 : -1)
        let fish = pt(x + 1 + swim, bowl.midY + 2)
        let gold = PreviewRGB(1, 0.55, 0.2)
        let flick = reduceMotion ? 0 : sin(time * 7) * 0.8
        inside.fill(poly([pt(fish.x - 2.6 * facing, fish.y), pt(fish.x - 6.6 * facing, fish.y - 2.8 + flick), pt(fish.x - 5.2 * facing, fish.y),
                          pt(fish.x - 6.6 * facing, fish.y + 2.8 + flick)]), with: solid(gold.mix(.white, 0.25), 0.9))
        inside.fill(poly([pt(fish.x - 1 * facing, fish.y - 1.8), pt(fish.x + 1.2 * facing, fish.y - 3.4), pt(fish.x + 1.6 * facing, fish.y - 1.6)]), with: solid(gold.mix(.black, 0.1)))
        inside.fill(Path(ellipseIn: CGRect(x: fish.x - 3.7, y: fish.y - 2.1, width: 7.4, height: 4.2)), with: vertical([gold.mix(.white, 0.3), gold, gold.mix(.black, 0.15)], fish.y - 2.1, fish.y + 2.1))
        var scales = inside
        scales.clip(to: Path(ellipseIn: CGRect(x: fish.x - 3.7, y: fish.y - 2.1, width: 7.4, height: 4.2)))
        scales.fill(Path(CGRect(x: fish.x - 0.8, y: fish.y - 3, width: 1.2, height: 6)), with: solid(.white, 0.84))
        inside.fill(circle(pt(fish.x + 2 * facing, fish.y - 0.5), 0.75), with: .color(.white))
        inside.fill(circle(pt(fish.x + 2.2 * facing, fish.y - 0.5), 0.4), with: .color(.black))
        for index in 0..<3 where !reduceMotion {
            let rise = fract(time / 2 + Double(index) / 3)
            inside.stroke(circle(pt(x + 3 + Double(index) * 2.2, bowl.maxY - 5 - rise * 12), 0.5 + rise * 0.4), with: .color(.white.opacity(0.7)), lineWidth: 0.45)
        }
        inside.fill(Path(ellipseIn: CGRect(x: bowl.minX + 1.4, y: surface - 1.1, width: bowl.width - 2.8, height: 2.2)), with: .color(.white.opacity(0.22)))

        // The glass: outline, rim, and where it catches the window.
        var glass = c
        glass.clip(to: Path(open))
        glass.stroke(Path(ellipseIn: bowl), with: .color(.white.opacity(night ? 0.42 : 0.8)), lineWidth: 0.8)
        if !p.isLight { glass.stroke(Path(ellipseIn: bowl.insetBy(dx: -0.5, dy: -0.5)), with: .color(.black.opacity(0.2)), lineWidth: 0.4) }
        c.stroke(Path(ellipseIn: CGRect(x: x - 6.9, y: bowl.minY + 1.3, width: 13.8, height: 2.3)), with: .color(.white.opacity(night ? 0.55 : 0.9)), lineWidth: 0.7)
        if p.isLight {
            c.stroke(Path(ellipseIn: CGRect(x: x - 7.3, y: bowl.minY + 1, width: 14.6, height: 2.9)), with: .color(.black.opacity(0.14)), lineWidth: 0.4)
            glass.stroke(Path(ellipseIn: bowl.insetBy(dx: -0.5, dy: -0.5)), with: .color(.black.opacity(0.14)), lineWidth: 0.4)
        }
        var shine = Path()
        shine.addArc(center: pt(bowl.midX, bowl.midY), radius: bowl.width / 2 - 2.4, startAngle: .degrees(152), endAngle: .degrees(212), clockwise: false)
        c.stroke(shine, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        c.fill(circle(pt(bowl.maxX - 5, bowl.minY + 6.6), 0.8), with: .color(.white.opacity(0.6)))
    }

    /// A fox sitting, brush swept round beside it.
    private func drawFox(_ c: inout GraphicsContext, x: Double, ground: Double, blink: Bool) {
        let coat = PreviewRGB(0.92, 0.48, 0.2).mix(p.red, 0.15)
        let cream = PreviewRGB(0.98, 0.95, 0.9), sock = PreviewRGB(0.24, 0.16, 0.13)
        let wag = reduceMotion ? 0 : sin(time * 1.3) * 3

        let tip = pt(x + 16.5 + wag, ground - 14.5)
        var tail = Path()
        tail.move(to: pt(x + 4, ground - 1.2))
        tail.addQuadCurve(to: tip, control: pt(x + 22, ground + 0.8))
        tail.addQuadCurve(to: pt(x + 5, ground - 7.4), control: pt(x + 11, ground - 6.6))
        tail.closeSubpath()
        c.fill(tail, with: .linearGradient(Gradient(colors: [coat.mix(.black, 0.14).color(), coat.mix(.white, 0.12).color()]), startPoint: pt(x + 5, ground), endPoint: tip))
        var brush = c
        brush.clip(to: tail)
        brush.fill(circle(tip, 5), with: solid(cream))
        brush.fill(circle(pt(tip.x - 3.4, tip.y + 4.4), 1.6), with: solid(cream))

        let body = CGRect(x: x - 7, y: ground - 16.6, width: 14, height: 17.4)
        c.fill(Path(ellipseIn: body), with: horizontal([coat.mix(.white, 0.12), coat, coat.mix(.black, 0.22)], body.minX, body.maxX))
        c.fill(Path(ellipseIn: CGRect(x: x - 3.6, y: ground - 13.6, width: 7.2, height: 11.6)), with: vertical([cream, cream.mix(coat, 0.15)], ground - 13.6, ground - 2))
        for paw in [x - 4.2, x + 0.7] {
            c.fill(rounded(CGRect(x: paw, y: ground - 7.6, width: 3.5, height: 7.6), 1.6), with: vertical([coat, sock, sock], ground - 7.6, ground))
        }

        let scarf = p.cyan.mix(p.blue, 0.34)
        c.fill(poly([pt(x - 6, ground - 15), pt(x + 6, ground - 15), pt(x, ground - 8)]), with: solid(scarf))
        c.fill(spark(at: pt(x, ground - 12), size: 2), with: solid(.white))
        let head = pt(x, ground - 22)
        var portrait = c
        pivot(&portrait, at: head, degrees: reduceMotion ? 0 : 5 * sin(time * 0.8) + 9 * impulse(at: petX))
        portrait.translateBy(x: x, y: head.y)
        portrait.scaleBy(x: 1.3, y: 1.25)
        portrait.translateBy(x: -x, y: -head.y)
        for side in [-1.0, 1.0] {
            portrait.fill(poly([pt(x + side * 1.5, head.y - 4), pt(x + side * 7, head.y - 11.2), pt(x + side * 7.2, head.y - 1)]), with: solid(coat.mix(.black, 0.1)))
            portrait.fill(poly([pt(x + side * 3.4, head.y - 4.6), pt(x + side * 6.4, head.y - 9), pt(x + side * 6.4, head.y - 3.4)]), with: solid(sock))
        }
        var face = Path()
        face.move(to: pt(head.x - 7.6, head.y - 3))
        face.addQuadCurve(to: pt(head.x + 7.6, head.y - 3), control: pt(head.x, head.y - 9.4))
        face.addLine(to: pt(head.x, head.y + 6.2))
        face.closeSubpath()
        portrait.fill(face, with: vertical([coat.mix(.white, 0.12), coat], head.y - 7, head.y + 6))
        var cheeks = Path()
        cheeks.move(to: pt(head.x - 7.6, head.y - 2))
        cheeks.addLine(to: pt(head.x, head.y + 6.2))
        cheeks.addLine(to: pt(head.x + 7.6, head.y - 2))
        cheeks.addQuadCurve(to: pt(head.x - 7.6, head.y - 2), control: pt(head.x, head.y + 1.2))
        portrait.fill(cheeks, with: solid(cream))
        portrait.fill(circle(pt(head.x, head.y + 5.2), 1.1), with: solid(PreviewRGB(0.1, 0.08, 0.08)))
        portrait.fill(circle(pt(head.x - 0.3, head.y + 4.9), 0.3), with: .color(.white.opacity(0.5)))
        for side in [-1.0, 1.0] {
            drawEye(&portrait, at: pt(head.x + side * 3.1, head.y - 1.9), radius: 1.4, iris: PreviewRGB(0.78, 0.5, 0.12), blink: blink)
        }
    }

    /// One eye: iris, pupil, and a catchlight; a curved lid mid-blink.
    private func drawEye(_ c: inout GraphicsContext, at eye: CGPoint, radius: Double, iris: PreviewRGB, blink: Bool, slit: Bool = false) {
        if blink {
            var lid = Path()
            lid.move(to: pt(eye.x - radius, eye.y))
            lid.addQuadCurve(to: pt(eye.x + radius, eye.y), control: pt(eye.x, eye.y + radius * 0.7))
            c.stroke(lid, with: .color(.black.opacity(0.75)), style: StrokeStyle(lineWidth: 0.5, lineCap: .round))
            return
        }
        c.fill(circle(eye, radius), with: solid(iris))
        let pupil = slit
            ? CGRect(x: eye.x - radius * 0.47, y: eye.y - radius * 0.9, width: radius * 0.94, height: radius * 1.8)
            : CGRect(x: eye.x - radius * 0.55, y: eye.y - radius * 0.55, width: radius * 1.1, height: radius * 1.1)
        let gaze = reduceMotion ? 0 : sin(time * 0.95) * 0.13
        let look = pulse.map { min(1, max(-1, ($0.location.x - petX) / 40)) * sin(.pi * $0.age / 1.4) } ?? 0
        let dx = (gaze + 0.22 * look) * radius
        c.fill(Path(ellipseIn: pupil.offsetBy(dx: dx, dy: 0)), with: .color(.black))
        c.fill(circle(pt(eye.x + dx - radius * 0.35, eye.y - radius * 0.4), radius * 0.28), with: .color(.white.opacity(0.9)))
    }
}
