//
//  AppearanceLandscapeArt.swift
//  rootshell
//
//  The cottage by the lake in the Appearance picker: the theme's room, seen
//  from outside. Painted once by day and once by night, in three layers that
//  AppearanceLandscape.metal stands in front of its sky. A card is 100 units
//  tall, with y up.
//

import SwiftUI

nonisolated struct AppearanceLandscapeArt {
    /// Whose companion lives here: out on the grass by day, in at the window by night, in the coat they wear at home.
    let resident: ThemeRoomState

    /// Must match `layers` in AppearanceLandscape.metal: rows in the atlas, day then night.
    private static let width = 400.0
    private static let heights = [40.0, 26, 78]
    private static let pixelsPerUnit = 5.0
    static var atlasSize: CGSize { CGSize(width: width * pixelsPerUnit, height: heights.reduce(0, +) * 2 * pixelsPerUnit) }

    @MainActor
    static func atlas(resident: ThemeRoomState) -> Image? {
        let home = resident.painted()
        let renderer = ImageRenderer(content: Canvas { context, _ in
            AppearanceLandscapeArt(resident: home).draw(&context)
        }.frame(width: atlasSize.width, height: atlasSize.height))
        renderer.scale = 1
        return renderer.cgImage.map { Image(decorative: $0, scale: 1) }
    }

    func draw(_ context: inout GraphicsContext) {
        var top = 0.0
        for isDay in [true, false] {
            for (index, height) in Self.heights.enumerated() {
                var c = context
                c.scaleBy(x: Self.pixelsPerUnit, y: Self.pixelsPerUnit)
                c.clip(to: Path(CGRect(x: 0, y: top, width: Self.width, height: height)))
                c.translateBy(x: 0, y: top + height)
                c.scaleBy(x: 1, y: -1)
                let painter = ScenicPainter(look: Self.look(isDay: isDay), period: Self.width, height: height)
                switch index {
                case 0: painter.lakeMountains(&c)
                case 1: painter.farShore(&c)
                default: painter.homestead(&c, resident: resident)
                }
                top += height
            }
        }
    }

    /// The colors of the countryside itself; this scene isn't about the theme.
    private static func look(isDay: Bool) -> ScenicLook {
        let palette = ThemeRoomPalette(background: isDay ? "f4f4f2" : "14182a", foreground: isDay ? "2c3040" : "d8def0", cursor: "ffffff",
                                       palette: ["30343f", "cf4a42", "5fa85a", "f1c35c", "4a86d8", "bf78c4", "4ab6c0", "c8ccd8"])
        var room = ThemeRoom(name: "", isLight: isDay)
        room.style = .apartment
        room.view = .sky
        room.feature = .standard
        return ScenicLook(palette: palette, accent: palette.blue, room: room)
    }
}

// MARK: - Layers

private nonisolated extension ScenicPainter {
    var meadow: PreviewRGB { night ? PreviewRGB(0.09, 0.17, 0.19) : PreviewRGB(0.40, 0.66, 0.33) }

    func shape(_ start: (Double, Double), _ curves: [((Double, Double), (Double, Double), (Double, Double))]) -> Path {
        var path = Path()
        path.move(to: pt(start.0, start.1))
        for curve in curves { path.addCurve(to: pt(curve.2.0, curve.2.1), control1: pt(curve.0.0, curve.0.1), control2: pt(curve.1.0, curve.1.1)) }
        path.closeSubpath()
        return path
    }

    func lakeMountains(_ c: inout GraphicsContext) {
        func tone(_ color: PreviewRGB) -> PreviewRGB { night ? color.mix(PreviewRGB(0.09, 0.12, 0.27), 0.66) : color }
        for (layer, blend) in [(0, 0.55), (1, 0.16)] {
            let count = layer == 0 ? 11.0 : 8.0
            for index in 0..<Int(count) {
                let x = (Double(index) + 0.25 + 0.5 * hash(index, 301 + layer)) / count * period
                let tall = (layer == 0 ? 21.0 : 15) + 12 * hash(index, 303 + layer), half = tall * (1.05 + 0.4 * hash(index, 305 + layer))
                place(&c, x, reach: half * 1.4) { local in
                    let spine: [(Double, Double)] = [(0, tall), (1.3, tall * 0.84), (-0.5, tall * 0.70), (2.1, tall * 0.52), (0.9, tall * 0.34), (2.6, tall * 0.16), (1.6, -1)]
                    let left = [(-half * 0.24, tall * 0.70), (-half * 0.42, tall * 0.55), (-half * 0.68, tall * 0.30)]
                    let right = [(half * 0.20, tall * 0.76), (half * 0.45, tall * 0.50), (half * 0.72, tall * 0.26)]
                    let rock = tone(PreviewRGB(0.50, 0.56, 0.68)).mix(haze, blend), dark = tone(PreviewRGB(0.33, 0.39, 0.54)).mix(haze, blend)
                    let faceL = poly([(0, tall)] + left + [(-half, -1)] + spine.reversed().dropLast()), faceR = poly(spine + [(half, -1)] + right.reversed())
                    local.fill(faceL, with: rise([rock.mix(meadow.mix(haze, blend), 0.45), rock], 0, tall * 0.6))
                    local.fill(faceR, with: rise([dark.mix(meadow.mix(haze, blend), 0.35), dark], 0, tall * 0.6))
                    // Snow, running further down the gullies than the ribs.
                    let snow = tone(.white).mix(haze, blend * 0.7), blue = tone(PreviewRGB(0.70, 0.79, 0.94)).mix(haze, blend * 0.7)
                    for (face, color, side) in [(faceL, snow, -1.0), (faceR, blue, 1.0)] {
                        var cap = local
                        cap.clip(to: face)
                        var line: [(Double, Double)] = [(0, tall + 1), (side * half, tall + 1)]
                        for step in stride(from: 8, through: 0, by: -1) {
                            let t = Double(step) / 8
                            line.append((side * half * t, tall * (0.62 - 0.05 * t + (step % 2 == 0 ? 0.10 : -0.09) * (0.6 + 0.6 * hash(step, 307 + index)))))
                        }
                        cap.fill(poly(line), with: .color(color.color(0.96)))
                    }
                }
            }
        }
        c.fill(rect(-1, 0, period + 2, 13), with: fade(haze.mix(.white, night ? 0 : 0.35), [0.75, 0], 0, 13))
    }

    func farShore(_ c: inout GraphicsContext) {
        let back = rolling(11.5, 5.5, waves: 4, phase: 0.9), front = rolling(5.2, 2.8, waves: 5, phase: 3.0)
        let far = meadow.mix(haze, 0.46), near = meadow.mix(haze, 0.22)
        c.fill(land(back), with: rise([far.mix(haze, 0.35), far, far.mix(lit, 0.14)], 0, 16))
        for index in 0..<74 {
            let x = (Double(index) + hash(index, 311)) / 74 * period
            place(&c, x, reach: 3) { fir(&$0, back(x) - 1.0 - 3 * hash(index, 312), 3.6 + 2.4 * hash(index, 313), far.mix(.black, night ? 0.22 : 0.18)) }
        }
        c.fill(land(front), with: rise([near.mix(.black, 0.14), near, near.mix(lit, 0.18)], 0, 8))
        // A village around a steeple, far enough off to be only shapes and lights.
        for (index, spec) in [(263.0, 4.2), (268.5, 3.4), (276, 4.0), (281.4, 3.2), (147, 3.6), (322, 3.8), (60, 3.6)].enumerated() {
            let (x, size) = spec
            place(&c, x, reach: 6) { local in
                let base = front(x) - 0.3, wall = night ? PreviewRGB(0.24, 0.26, 0.38) : PreviewRGB(0.96, 0.93, 0.87)
                let roof = PreviewRGB(0.66, 0.32, 0.26).mix(haze, 0.15).mix(.black, night ? 0.5 : 0)
                if night { glow(&local, 0, base + size * 0.3, size * 1.5, lamp, 0.5) }
                local.fill(rect(-size / 2, base, size, size * 0.55), with: .color(wall.color()))
                local.fill(poly([(-size * 0.62, base + size * 0.5), (0, base + size * 1.02), (size * 0.62, base + size * 0.5)]), with: .color(roof.color()))
                for px in [-0.28, 0.08] { local.fill(rect(size * px, base + size * 0.16, size * 0.2, size * 0.2), with: .color((night ? lamp : PreviewRGB(0.45, 0.55, 0.66)).color())) }
                guard index == 1 else { return }
                local.fill(rect(size * 0.7, base, size * 0.42, size * 1.5), with: .color(wall.color()))
                local.fill(poly([(size * 0.62, base + size * 1.5), (size * 0.91, base + size * 2.6), (size * 1.2, base + size * 1.5)]), with: .color(roof.color()))
            }
        }
        for index in 0..<46 {
            let x = (Double(index) + hash(index, 315)) / 46 * period
            place(&c, x, reach: 3) { oak(&$0, front(x) - 0.6 - 2.4 * hash(index, 316), 3.4 + 2.2 * hash(index, 317), near.mix(.black, 0.12), index + 320) }
        }
        // Reeds and the shadow of the bank along the waterline.
        c.fill(rect(-1, 0, period + 2, 0.9), with: fade(near.mix(.black, 0.5), [0.8, 0], 0, 0.9))
    }

    /// How high the near bank stands. It falls away to the right, down to the water.
    func bank(_ x: Double) -> Double {
        let t = (x - 200) / 100
        let fall = 25.5 - 13.5 / (1 + exp(-(t - 0.12) * 7.5))
        return fall + 1.6 * sin(x * 0.045 + 0.6) + 0.8 * sin(x * 0.11 + 2)
    }

    func homestead(_ c: inout GraphicsContext, resident: ThemeRoomState) {
        place(&c, 105, reach: 30) { oak(&$0, bank(105) - 1, 47, meadow.mix(.black, 0.06), 340) }
        oakAt(&c, 62, 38, 341); oakAt(&c, 26, 44, 342)
        for (index, x) in [118.0, 124, 171, 178].enumerated() { place(&c, x, reach: 10) { fir(&$0, bank(x) - 1, 26 + 9 * hash(index, 345), meadow.mix(PreviewRGB(0.08, 0.30, 0.26), 0.6)) } }
        for (index, x) in [330.0, 342, 351, 372, 388].enumerated() { place(&c, x, reach: 10) { fir(&$0, bank(x) - 1, 30 + 12 * hash(index, 346), meadow.mix(PreviewRGB(0.08, 0.30, 0.26), 0.6)) } }

        jetty(&c)
        // The bank, mown in soft bands.
        let ground = land(bank)
        c.fill(ground, with: rise([meadow.mix(.black, 0.38), meadow.mix(.black, 0.06), meadow.mix(lit, 0.20)], 0, 28))
        var mown = c
        mown.clip(to: ground)
        for index in 0..<9 {
            let y = 2.5 + Double(index) * 2.9
            var band = Path()
            band.move(to: pt(0, y + bank(0) - 25))
            for x in stride(from: 0.0, through: period, by: 8) { band.addLine(to: pt(x, y + (bank(x) - 25) * 0.86 + sin(x * 0.05 + Double(index)) * 0.5)) }
            mown.stroke(band, with: .color((index % 2 == 0 ? lit : .black).color(night ? 0.045 : 0.075)), lineWidth: 1.5)
        }
        path(&mown)
        cottage(&c, resident: resident)
        garden(&c)
        if !night { pet(&c, resident, x: 199, y: bank(199) - 6.4, size: 0.345) }
        foreground(&c)
    }

    func oakAt(_ c: inout GraphicsContext, _ x: Double, _ size: Double, _ salt: Int) {
        place(&c, x, reach: size) { oak(&$0, bank(x) - 1, size, meadow.mix(.black, 0.06), salt) }
    }

    /// The room's own companion, `size` card units to one of the room's.
    func pet(_ c: inout GraphicsContext, _ resident: ThemeRoomState, x: Double, y: Double, size: Double) {
        let painter = ThemeRoomPainter(state: resident, time: 1.2, reduceMotion: true, span: 0...360, ceiling: 0)
        var local = c
        local.translateBy(x: x, y: y)
        local.scaleBy(x: size, y: -size)
        local.translateBy(x: -270, y: -120)
        painter.drawCompanion(&local)
    }

    // MARK: Cottage

    func cottage(_ c: inout GraphicsContext, resident: ThemeRoomState) {
        var c = c
        c.translateBy(x: 148, y: bank(148) - 2.4)
        let plaster = night ? PreviewRGB(0.30, 0.31, 0.42) : PreviewRGB(0.97, 0.94, 0.86)
        let timber = PreviewRGB(0.42, 0.29, 0.20).mix(.black, night ? 0.45 : 0)
        let stone = night ? PreviewRGB(0.24, 0.25, 0.34) : PreviewRGB(0.68, 0.66, 0.63)
        let slate = night ? PreviewRGB(0.15, 0.17, 0.28) : PreviewRGB(0.36, 0.42, 0.52)
        let sunny = PreviewRGB(1, 0.97, 0.85)

        // Its shadow on the grass, and at night its light.
        c.fill(Path(ellipseIn: CGRect(x: -31, y: -3.4, width: 64, height: 7)), with: .color(.black.opacity(night ? 0.35 : 0.22)))
        if night {
            glow(&c, 10, 8, 34, lamp, 0.42)
            glow(&c, -12, 8, 17, lamp, 0.34)
        }

        // Chimney, behind the ridge.
        c.fill(rect(13.5, 28, 5.4, 15), with: across([stone.mix(sunny, night ? 0.05 : 0.3), stone, stone.mix(.black, 0.3)], 13.5, 18.9))
        for row in 0..<5 { for column in 0..<2 {
            c.fill(rect(13.9 + Double(column) * 2.5 + (row % 2 == 0 ? 0 : 0.6), 33 + Double(row) * 1.9, 2.0, 1.3, 0.3), with: .color(stone.mix(row % 2 == column ? .black : .white, 0.12).color(0.8)))
        } }
        c.fill(rect(12.8, 42.4, 6.8, 1.5, 0.3), with: .color(stone.mix(.black, 0.25).color()))

        // Walls: plaster between timbers, on a stone footing.
        c.fill(rect(-24, 0, 48, 20), with: rise([plaster.mix(.black, 0.14), plaster, plaster.mix(.black, 0.10)], 0, 20))
        c.fill(rect(-24.6, -1, 49.2, 4.2), with: .color(stone.mix(.black, 0.28).color()))
        for index in 0..<30 {
            let row = index / 15, x = -24.4 + Double(index % 15) * 3.3 + (row == 0 ? 0 : 1.5)
            guard x < 22.6 else { continue }
            c.fill(rect(x, -0.7 + Double(row) * 1.95, 2.9, 1.6, 0.6), with: .color(stone.mix(hash(index, 351) > 0.5 ? .white : .black, 0.16 * hash(index, 352)).color()))
        }
        for x in [-24.0, -5.4, 22.2] { c.fill(rect(x, 2.6, 1.8, 17.6), with: across([timber.mix(sunny, 0.2), timber, timber.mix(.black, 0.25)], x, x + 1.8)) }
        c.fill(rect(-24, 18.2, 48, 1.6), with: .color(timber.color()))
        var brace = Path()
        brace.move(to: pt(-22.4, 13)); brace.addLine(to: pt(-17.6, 18.4))
        brace.move(to: pt(22.4, 13)); brace.addLine(to: pt(18.6, 18.4))
        c.stroke(brace, with: .color(timber.color()), lineWidth: 1.2)

        window(&c, resident: resident, timber: timber)

        // Roof: courses of rounded slates under a ridge, throwing shade on the wall.
        c.fill(rect(-24, 15.4, 48, 3.2), with: fade(.black, [0, night ? 0.4 : 0.26], 15.4, 18.6))
        let roof = poly([(-29, 17.6), (-19.5, 38), (19.5, 38), (29, 17.6)])
        c.fill(roof, with: rise([slate.mix(.black, 0.25), slate, slate.mix(sunny, night ? 0.06 : 0.22)], 17.6, 38))
        var slates = c
        slates.clip(to: roof)
        for row in 0..<11 {
            let y = 17.4 + Double(row) * 1.95
            for column in 0..<22 {
                let x = -30 + Double(column) * 2.8 + (row % 2 == 0 ? 0 : 1.4), roll = hash(row * 40 + column, 353)
                var tile = Path()
                tile.move(to: pt(x, y + 2.3))
                tile.addLine(to: pt(x, y + 0.9))
                tile.addQuadCurve(to: pt(x + 2.7, y + 0.9), control: pt(x + 1.35, y - 0.6))
                tile.addLine(to: pt(x + 2.7, y + 2.3))
                slates.fill(tile, with: .color((roll > 0.5 ? PreviewRGB.white : .black).color((night ? 0.05 : 0.09) * abs(roll - 0.5) * 2)))
                slates.stroke(tile, with: .color(.black.opacity(night ? 0.22 : 0.16)), lineWidth: 0.24)
            }
        }
        c.fill(rect(-20.6, 37.2, 41.2, 1.7, 0.7), with: rise([slate.mix(.black, 0.35), slate.mix(sunny, 0.2)], 37.2, 38.9))
        c.fill(poly([(-29.6, 16.8), (29.6, 16.8), (29.1, 18.3), (-29.1, 18.3)]), with: .color(timber.mix(sunny, night ? 0.05 : 0.16).color()))

        porch(&c, plaster: plaster, timber: timber, slate: slate)

        // Climbing roses up the corner post.
        let leaf = meadow.mix(.black, 0.16)
        for index in 0..<26 {
            let t = hash(index, 355), x = 20.2 + 4.4 * hash(index, 356), y = 1 + 19 * t * t
            c.fill(disc(x, y, 1.0 + 0.6 * hash(index, 357)), with: .color(leaf.mix(index % 3 == 0 ? lit : .black, 0.16).color()))
        }
        for index in 0..<9 {
            c.fill(disc(20.6 + 3.8 * hash(index, 358), 2.5 + 14 * hash(index, 359), 0.62), with: .color(p.red.mix(.white, 0.25).mix(.black, night ? 0.4 : 0).color()))
        }
    }

    /// The room's window from outside: pendant, sofa, a picture with the mark, and at night someone at the sill.
    func window(_ c: inout GraphicsContext, resident: ThemeRoomState, timber: PreviewRGB) {
        let frame = CGRect(x: -1.6, y: 4.6, width: 21.6, height: 12.4)
        let trim = night ? PreviewRGB(0.42, 0.43, 0.56) : PreviewRGB.white
        c.fill(rect(frame.minX - 1, frame.minY - 1, frame.width + 2, frame.height + 2, 0.5), with: .color(trim.mix(.black, 0.1).color()))
        var inside = c
        inside.clip(to: Path(frame))
        let wall = night ? PreviewRGB(1, 0.80, 0.50) : PreviewRGB(0.34, 0.42, 0.52)
        inside.fill(Path(frame), with: rise([wall.mix(PreviewRGB(0.75, 0.42, 0.24), night ? 0.5 : 0.1), wall, wall.mix(night ? .white : .black, 0.18)], frame.minY, frame.maxY))
        let sofa = p.blue.mix(.black, night ? 0.28 : 0.42)
        inside.fill(rect(1.4, 4.0, 14.6, 6.2, 1.6), with: rise([sofa.mix(.black, 0.25), sofa], 4, 10.2))
        for (x, color) in [(2.6, p.yellow), (12.2, p.red)] { inside.fill(rect(x, 6.6, 2.9, 2.9, 0.6), with: .color(color.mix(.black, night ? 0.12 : 0.35).color())) }
        inside.fill(rect(1.6, 11.6, 5.4, 4.0, 0.2), with: .color(PreviewRGB(0.16, 0.18, 0.26).color(night ? 1 : 0.7)))
        hashMark(&inside, 4.3, 13.6, 2.5, p.cyan.mix(.white, 0.2))
        // The pendant and its light.
        inside.fill(rect(10.6, 14.6, 0.16, 3), with: .color(PreviewRGB(0.2, 0.2, 0.24).color()))
        inside.fill(poly([(8.9, 13.0), (12.5, 13.0), (11.3, 14.8), (10.1, 14.8)]), with: .color(p.cyan.mix(.black, night ? 0.1 : 0.4).color()))
        if night {
            glow(&inside, 10.7, 12.6, 8, PreviewRGB(1, 0.95, 0.75), 0.85)
            inside.fill(Path(ellipseIn: CGRect(x: 9.7, y: 12.3, width: 2, height: 1.2)), with: .color(.white))
        }
        // Curtains drawn back.
        for side in [0.0, 1.0] {
            let x = side == 0 ? frame.minX : frame.maxX
            let dir = side == 0 ? 1.0 : -1.0
            let cloth = p.magenta.mix(.white, 0.25).mix(.black, night ? 0.12 : 0.18)
            inside.fill(shape((x, frame.maxY), [((x + dir * 4.2, frame.maxY), (x + dir * 3.6, 12), (x + dir * 1.4, 8.6)), ((x + dir * 2.8, 7), (x + dir * 2.8, 6), (x + dir * 2.8, 4)), ((x, 4), (x, 4), (x, 4))]),
                        with: across([cloth, cloth.mix(.black, 0.28), cloth.mix(.white, 0.1)], x, x + dir * 3.6))
        }
        if night { pet(&inside, resident, x: 16.2, y: 4.2, size: 0.215) }
        // Glazing bars, and by day the sky lying across the glass.
        if !night {
            inside.fill(Path(frame), with: fade(PreviewRGB(0.78, 0.90, 1), [0.10, 0.42], frame.minY, frame.maxY))
            for (x, w) in [(1.0, 4.4), (7.2, 1.5)] { inside.fill(poly([(x, frame.minY), (x + w, frame.minY), (x + w + 7, frame.maxY), (x + 7, frame.maxY)]), with: .color(.white.opacity(0.20))) }
        }
        for x in [5.5, 12.6] { c.fill(rect(x, frame.minY, 0.55, frame.height), with: .color(trim.color())) }
        c.fill(rect(frame.minX, 12.8, frame.width, 0.55), with: .color(trim.color()))
        // A box of geraniums under it.
        c.fill(rect(-2.6, 1.6, 23.6, 2.4, 0.4), with: rise([timber.mix(.black, 0.25), timber.mix(lit, 0.2)], 1.6, 4))
        for index in 0..<30 {
            let x = -2 + 22.4 * hash(index, 361), y = 3.9 + 1.7 * hash(index, 362)
            c.fill(disc(x, y, 0.75), with: .color(meadow.mix(index % 2 == 0 ? .black : lit, 0.2).color()))
        }
        for index in 0..<22 {
            c.fill(disc(-1.8 + 22 * hash(index, 363), 4.5 + 1.5 * hash(index, 364), 0.55), with: .color([p.red, p.yellow, p.magenta, .white][index % 4].mix(.black, night ? 0.35 : 0).color()))
        }
    }

    /// A gabled porch over a round-topped door, with a lantern beside it.
    func porch(_ c: inout GraphicsContext, plaster: PreviewRGB, timber: PreviewRGB, slate: PreviewRGB) {
        let x = -14.2
        c.fill(poly([(x - 8, 0), (x + 8, 0), (x + 8, 20), (x, 30), (x - 8, 20)]), with: across([plaster.mix(lit, night ? 0.06 : 0.12), plaster, plaster.mix(.black, 0.12)], x - 8, x + 8))
        for step in 0..<2 { c.fill(rect(x - 6.4 + Double(step), -1.6 + Double(step) * 1.3, 12.8 - Double(step) * 2, 1.5, 0.3), with: .color((night ? PreviewRGB(0.28, 0.29, 0.38) : PreviewRGB(0.74, 0.72, 0.68)).mix(.black, 0.12 * Double(1 - step)).color())) }
        var door = Path()
        door.move(to: pt(x - 3.9, 1)); door.addLine(to: pt(x - 3.9, 11.4))
        door.addCurve(to: pt(x + 3.9, 11.4), control1: pt(x - 3.9, 16.4), control2: pt(x + 3.9, 16.4))
        door.addLine(to: pt(x + 3.9, 1)); door.closeSubpath()
        c.stroke(door, with: .color(timber.color()), lineWidth: 2)
        let red = p.red.mix(.black, night ? 0.38 : 0.04)
        c.fill(door, with: across([red.mix(lit, 0.14), red, red.mix(.black, 0.22)], x - 3.9, x + 3.9))
        for plank in [-1.95, 0, 1.95] { c.fill(rect(x + plank - 0.1, 1, 0.2, 13.4), with: .color(.black.opacity(0.22))) }
        c.fill(rect(x - 1.5, 9.4, 3, 2.8, 0.5), with: .color((night ? lamp.mix(.white, 0.15) : PreviewRGB(0.62, 0.76, 0.86)).color()))
        c.fill(disc(x + 2.6, 6.8, 0.42), with: .color(PreviewRGB(0.94, 0.76, 0.36).color()))
        c.fill(disc(x, 21.6, 2.0), with: .color(timber.color()))
        c.fill(disc(x, 21.6, 1.45), with: .color((night ? lamp : PreviewRGB(0.55, 0.70, 0.84)).color()))
        c.fill(rect(x - 0.15, 20.2, 0.3, 2.9), with: .color(timber.color()))
        c.fill(rect(x - 1.45, 21.45, 2.9, 0.3), with: .color(timber.color()))
        // Bargeboards.
        for side in [-1.0, 1.0] {
            c.fill(poly([(x, 33.2), (x + side * 11, 19.2), (x + side * 9.6, 17.6), (x, 29.8)]), with: .color(slate.mix(side < 0 ? lit : .black, night ? 0.06 : 0.16).color()))
            c.fill(poly([(x, 30.4), (x + side * 9.7, 18.2), (x + side * 9.0, 17.4), (x, 28.8)]), with: .color(timber.mix(lit, 0.12).color()))
        }
        // The lantern.
        c.fill(rect(x + 5.9, 12.8, 1.4, 0.3), with: .color(PreviewRGB(0.12, 0.12, 0.15).color()))
        if night { glow(&c, x + 6.9, 11.4, 6.5, lamp, 0.9) }
        c.fill(rect(x + 6.2, 10.3, 1.4, 2.2, 0.3), with: .color((night ? lamp.mix(.white, 0.5) : PreviewRGB(0.88, 0.86, 0.74)).color()))
        c.fill(poly([(x + 5.8, 12.4), (x + 8.0, 12.4), (x + 6.9, 13.5)]), with: .color(PreviewRGB(0.12, 0.12, 0.15).color()))
    }

    // MARK: Garden

    /// Stepping stones from the door toward the water.
    func path(_ c: inout GraphicsContext) {
        let stone = night ? PreviewRGB(0.32, 0.33, 0.43) : PreviewRGB(0.80, 0.77, 0.71)
        for index in 0..<13 {
            let t = Double(index) / 12, x = 133.8 + 82 * pow(t, 1.45), y = bank(133.8) - 4.4 - 13.2 * pow(t, 0.8)
            let w = 5.2 + 5.2 * t, h = 1.5 + 1.5 * t
            c.fill(Path(ellipseIn: CGRect(x: x - w / 2, y: y - h / 2 - 0.45, width: w, height: h)), with: .color(.black.opacity(0.24)))
            c.fill(Path(ellipseIn: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)), with: rise([stone.mix(.black, 0.16), stone], y - h / 2, y + h / 2))
        }
    }

    func garden(_ c: inout GraphicsContext) {
        // Picket fence, and a mailbox with its flag up.
        let paint = night ? PreviewRGB(0.40, 0.42, 0.56) : PreviewRGB(0.99, 0.98, 0.95)
        for x in stride(from: 88.0, to: 126, by: 2.7) {
            let y = bank(x) - 7.2
            c.fill(poly([(x, y), (x + 1.4, y), (x + 1.4, y + 6.4), (x + 0.7, y + 7.4), (x, y + 6.4)]), with: across([paint, paint.mix(.black, 0.14)], x, x + 1.4))
        }
        for lift in [1.7, 4.6] {
            var rail = Path()
            rail.move(to: pt(87, bank(87) - 7.2 + lift))
            for x in stride(from: 87.0, through: 126.5, by: 3) { rail.addLine(to: pt(x, bank(x) - 7.2 + lift)) }
            c.stroke(rail, with: .color(paint.mix(.black, 0.1).color()), lineWidth: 0.9)
        }
        let my = bank(181) - 5.4
        c.fill(rect(181, my, 1.0, 7.6), with: .color(PreviewRGB(0.45, 0.34, 0.25).mix(.black, night ? 0.45 : 0).color()))
        c.fill(rect(178.6, my + 7, 6.4, 3.7, 1.6), with: rise([p.blue.mix(.black, night ? 0.5 : 0.2), p.blue.mix(.white, night ? 0 : 0.2)], my + 7, my + 10.7))
        c.fill(rect(184.2, my + 8.4, 0.5, 3.6), with: .color(p.red.mix(.black, night ? 0.3 : 0).color()))
        c.fill(rect(184.2, my + 10.8, 1.9, 1.2), with: .color(p.red.mix(.black, night ? 0.3 : 0).color()))
        // Beds of flowers either side of the steps, and shrubs against the wall.
        for (index, x) in [124.5, 145.6, 173.6].enumerated() { place(&c, x, reach: 8) { shrub(&$0, bank(x) - 3.4, 6.2, meadow.mix(.black, 0.1), index + 370) } }
        for index in 0..<70 {
            let x = 92 + 100 * hash(index, 371)
            guard abs(x - 133.8) > 5 else { continue }
            let y = bank(x) - 5.6 - 5.5 * hash(index, 372), tall = 1.5 + 1.8 * hash(index, 373)
            guard y > pathTop(x) || y < pathTop(x) - 5 else { continue }
            c.stroke(Path { $0.move(to: pt(x, y)); $0.addLine(to: pt(x + 0.3, y + tall)) }, with: .color(meadow.mix(.black, 0.3).color()), lineWidth: 0.28)
            let color = [p.red, p.yellow, .white, p.magenta, p.blue][index % 5].mix(.black, night ? 0.42 : 0)
            for petal in 0..<5 {
                let a = Double(petal) * 1.257
                c.fill(disc(x + 0.3 + cos(a) * 0.46, y + tall + sin(a) * 0.46, 0.40), with: .color(color.color()))
            }
            c.fill(disc(x + 0.3, y + tall, 0.32), with: .color(p.yellow.mix(.black, night ? 0.35 : 0.05).color()))
        }
    }

    private func pathTop(_ x: Double) -> Double {
        let t = pow(min(max((x - 133.8) / 82, 0), 1), 1 / 1.45)
        return bank(133.8) - 2.4 - 13.2 * pow(t, 0.8)
    }

    /// A jetty with a rowing boat tied up, and lanterns that light at dusk.
    func jetty(_ c: inout GraphicsContext) {
        let wood = PreviewRGB(0.55, 0.42, 0.31).mix(.black, night ? 0.5 : 0)
        for x in [236.0, 246, 256] { c.fill(rect(x, 6, 1.5, 15.6), with: across([wood.mix(lit, 0.15), wood.mix(.black, 0.35)], x, x + 1.5)) }
        c.fill(poly([(222, 15.6), (260, 17.6), (262, 19.4), (222, 18.2)]), with: rise([wood.mix(.black, 0.3), wood.mix(lit, 0.24)], 15.6, 19.4))
        for x in stride(from: 226.0, to: 260, by: 2.6) { c.fill(rect(x, 16.2, 0.2, 2.9), with: .color(.black.opacity(0.2))) }
        c.fill(rect(257.2, 18.6, 0.8, 9), with: .color(wood.mix(.black, 0.2).color()))
        if night { glow(&c, 257.6, 28.6, 9, lamp, 0.95) }
        c.fill(rect(256.5, 27.2, 2.2, 3.0, 0.5), with: .color((night ? lamp.mix(.white, 0.5) : PreviewRGB(0.90, 0.88, 0.78)).color()))
        c.fill(poly([(256, 30), (259.2, 30), (257.6, 31.6)]), with: .color(PreviewRGB(0.12, 0.12, 0.15).color()))
        var hull = Path()
        hull.move(to: pt(264, 17.4))
        hull.addCurve(to: pt(290, 18.4), control1: pt(268, 11.4), control2: pt(285, 11.4))
        hull.addQuadCurve(to: pt(264, 17.4), control: pt(277, 15.4))
        let red = p.red.mix(.black, night ? 0.45 : 0.05)
        c.fill(hull, with: rise([red.mix(.black, 0.35), red, red.mix(lit, 0.15)], 12.4, 18))
        c.stroke(Path { $0.move(to: pt(264, 17.4)); $0.addQuadCurve(to: pt(290, 18.4), control: pt(277, 15.4)) }, with: .color(PreviewRGB(0.96, 0.93, 0.86).mix(.black, night ? 0.45 : 0).color()), lineWidth: 0.9)
        c.stroke(Path { $0.move(to: pt(270, 13)); $0.addLine(to: pt(283, 21.5)) }, with: .color(wood.mix(lit, 0.2).color()), lineWidth: 0.7)
        c.stroke(Path { $0.move(to: pt(261, 18.6)); $0.addQuadCurve(to: pt(265.4, 17.2), control: pt(263, 15.8)) }, with: .color(PreviewRGB(0.86, 0.80, 0.66).mix(.black, night ? 0.45 : 0).color()), lineWidth: 0.35)
        // Reeds in the shallows.
        for index in 0..<46 {
            let x = (index % 2 == 0 ? 206.0 : 292) + 20 * hash(index, 381), tall = 9 + 9 * hash(index, 382), lean = (hash(index, 383) - 0.4) * 4
            c.stroke(Path { $0.move(to: pt(x, 8)); $0.addQuadCurve(to: pt(x + lean, 8 + tall), control: pt(x, 8 + tall * 0.6)) },
                     with: .color(meadow.mix(index % 3 == 0 ? lit : .black, 0.24).color()), style: StrokeStyle(lineWidth: 0.5, lineCap: .round))
            if index % 5 == 0 { c.stroke(Path { $0.move(to: pt(x + lean * 0.86, 8 + tall * 0.84)); $0.addLine(to: pt(x + lean, 8 + tall)) }, with: .color(PreviewRGB(0.42, 0.27, 0.17).mix(.black, night ? 0.45 : 0).color()), style: StrokeStyle(lineWidth: 1.2, lineCap: .round)) }
        }
    }

    func foreground(_ c: inout GraphicsContext) {
        for index in 0..<520 {
            let x = (Double(index) + hash(index, 391)) / 520 * period, tall = 2.6 + 3.6 * hash(index, 392), lean = (hash(index, 393) - 0.42) * 2.6
            var blade = Path()
            blade.move(to: pt(x - 0.3, -0.5))
            blade.addQuadCurve(to: pt(x + lean, tall), control: pt(x, tall * 0.6))
            blade.addQuadCurve(to: pt(x + 0.4, -0.5), control: pt(x + 0.5, tall * 0.6))
            blade.closeSubpath()
            c.fill(blade, with: rise([meadow.mix(.black, 0.55), meadow.mix(index % 4 == 0 ? lit : .black, 0.16)], 0, tall))
        }
        for index in 0..<44 {
            let x = hash(index, 394) * period, y = 3.0 + 3.2 * hash(index, 395)
            for petal in 0..<6 {
                let a = Double(petal) * 1.047
                c.fill(disc(x + cos(a) * 0.62, y + sin(a) * 0.62, 0.48), with: .color((index % 3 == 0 ? p.yellow : .white).mix(.black, night ? 0.45 : 0).color()))
            }
            c.fill(disc(x, y, 0.48), with: .color(PreviewRGB(0.95, 0.70, 0.22).mix(.black, night ? 0.4 : 0).color()))
        }
    }
}
