//
//  ThemeRoomPicture.swift
//  rootshell
//
//  One frame of the theme's room: the painter's sheets, lit by
//  ThemeRoomLight.metal, with the paint roller crossing between two rooms.
//

import SwiftUI

struct ThemeRoomPicture: View {
    /// Where the room's shader comes from; the headless checks bring their own.
    static var library = ShaderLibrary.default

    /// The room's time of day, kept small enough for the shader's floats.
    static func clock(_ date: Date) -> Double { date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 36_000) }

    /// The room fully open. A collapsed card shows a band of the same picture.
    let size: CGSize
    var band: CGFloat?
    var from: ThemeRoomState?
    let to: ThemeRoomState
    var progress = 1.0
    let time: Double
    var reduceMotion = false
    var pulse: ThemeRoomPulse?

    @Environment(\.displayScale) private var displayScale

    private var k: Double { ThemeRoomScene.scale(for: size) }
    private var extra: Double { (size.width / k - ThemeRoomScene.designWidth) / 2 }
    private var ceiling: Double { ThemeRoomScene.designHeight - size.height / k }

    var body: some View {
        let shown = min(size.height, band ?? size.height)
        let offset = ThemeRoomScene.bandOffset(size: size, band: shown)
        let repainting = !reduceMotion && progress < 1 ? from : nil
        var next = painter(to)
        let touch = reduceMotion ? nil : pulse.map {
            ThemeRoomPulse(location: CGPoint(x: $0.location.x / k - extra, y: ($0.location.y + offset) / k + ceiling), age: $0.age)
        }
        next.pulse = touch
        if repainting != nil { next.progress = max(0, progress) }
        let edge = next.rollerX
        // A piece well past the roller can't be seen, but one just past it still casts its shade.
        if repainting != nil { next.visible = -.infinity ... edge + 60 }

        return ZStack(alignment: .topLeading) {
            if let repainting {
                if let still = repainting.still {
                    still.resizable().frame(width: size.width, height: size.height)
                } else {
                    lit(old(repainting, pulse: touch, edge: edge))
                }
                lit(next, upTo: (edge + extra) * k)
            } else {
                lit(next)
            }
            Canvas { context, _ in
                context.scaleBy(x: k, y: k)
                context.translateBy(x: extra, y: -ceiling)
                if repainting != nil { next.drawRoller(&context) }
                next.drawSparks(&context)
            }
            .frame(width: size.width, height: size.height)
        }
        .offset(y: -offset)
        .frame(width: size.width, height: shown, alignment: .top)
        .clipped()
    }

    private func painter(_ state: ThemeRoomState) -> ThemeRoomPainter {
        ThemeRoomPainter(state: state, time: reduceMotion ? 3.4 : time, reduceMotion: reduceMotion, span: (-extra - 2)...(ThemeRoomScene.designWidth + extra + 2), ceiling: ceiling)
    }

    private func old(_ state: ThemeRoomState, pulse: ThemeRoomPulse?, edge: Double) -> ThemeRoomPainter {
        var painter = painter(state)
        painter.pulse = pulse
        painter.visible = edge - 60 ... .infinity
        return painter
    }

    /// The view wanders a little, and nearer things slide past further ones.
    private var camera: CGPoint {
        reduceMotion ? .zero : CGPoint(x: 1.7 * sin(time * 0.23), y: 0.35 * sin(time * 0.17))
    }

    /// `upTo` is where the roller has reached. The shader stops there itself: a mask would also
    /// cut away the sheets it samples, which on iOS leaves the new room unlit and unseen.
    private func lit(_ painter: ThemeRoomPainter, upTo edge: Double? = nil) -> some View {
        let size = size, k = k, extra = extra, ceiling = ceiling, sheets = ThemeRoomPainter.sheets
        let tall = size.height * Double(sheets)
        let values = painter.lighting(size: size, k: k, extra: extra, camera: camera)
        return Canvas { context, _ in
            for index in 0..<sheets {
                var sheet = context
                let top = Double(index) * size.height
                sheet.clip(to: Path(CGRect(x: 0, y: top, width: size.width, height: size.height)))
                sheet.translateBy(x: extra * k, y: top - ceiling * k)
                sheet.scaleBy(x: k, y: k)
                painter.drawSheet(index, &sheet)
            }
        }
        .frame(width: size.width, height: tall)
        .layerEffect(Self.library.themeRoomLight(.float(displayScale), .float(edge ?? size.width + 1), .floatArray(values)), maxSampleOffset: CGSize(width: size.width, height: tall))
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipped()
    }
}

extension ThemeRoomState {
    /// Holds the room as it looks now, so a repaint lights one room and not two. Never from inside a view's body.
    @MainActor
    func held(size: CGSize, scale: CGFloat, time: Double) -> ThemeRoomState {
        var state = self
        let renderer = ImageRenderer(content: ThemeRoomPicture(size: size, to: self, time: time).environment(\.displayScale, scale))
        renderer.scale = scale
        state.still = renderer.cgImage.map { Image(decorative: $0, scale: scale) }
        return state
    }
}
