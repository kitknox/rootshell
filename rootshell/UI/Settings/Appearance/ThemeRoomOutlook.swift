//
//  ThemeRoomOutlook.swift
//  rootshell
//
//  The land outside the room's window, painted once per theme. The sky, the
//  weather, and anything that moves are drawn over and under it each frame.
//

import SwiftUI

nonisolated struct ThemeRoomOutlook: Sendable {
    let image: Image

    /// In the window's own units, where the glass is 62 tall.
    static let size = CGSize(width: 190, height: 58)
    /// Where the landmark stands along the image, and along the glass.
    private static let landmark = 0.36

    /// Nil for rooms whose view has a drawing of its own: under water, out in space, or through stained glass.
    @MainActor
    init?(_ state: ThemeRoomState) {
        guard Self.isScenic(state.room) else { return nil }
        let renderer = ImageRenderer(content: Canvas { context, _ in Self.draw(&context, state) }.frame(width: Self.size.width, height: Self.size.height))
        renderer.scale = 7
        guard let rendered = renderer.cgImage else { return nil }
        image = Image(decorative: rendered, scale: 7)
    }

    static func isScenic(_ room: ThemeRoom) -> Bool {
        switch room.feature {
        case .reef, .abyss, .lookout, .vampire, .stainedGlass, .oasis, .surf: false
        default: room.view != .space && room.view != .ocean
        }
    }

    func draw(_ c: inout GraphicsContext, in glass: CGRect) {
        let x = glass.minX + (glass.width - Self.size.width) * Self.landmark
        c.draw(image, in: CGRect(x: x, y: glass.maxY - Self.size.height, width: Self.size.width, height: Self.size.height))
    }

    private static func draw(_ context: inout GraphicsContext, _ state: ThemeRoomState) {
        let look = ScenicLook(palette: state.palette, accent: state.palette.blue, room: state.room)
        // Each depth as metres per repeat and in height, units to the metre, the metre at the
        // landmark's place, and how far its foot sits below the sill.
        let depths: [(period: Double, height: Double, scale: Double, at: Double, drop: Double)] = switch look.world {
        case .tokyo, .city: [(144, 30, 1.8, 60, 0), (96, 15, 1.75, 21, 4)]
        case .alps: [(144, 30, 1.9, 76, 0), (96, 15, 2.1, 12, 3), (48, 7.5, 2.6, 14, 5)]
        case .forest: [(144, 30, 1.7, 40, 0), (96, 15, 2.6, 50, 4), (48, 7.5, 3.4, 20, 7)]
        case .desert: [(144, 30, 1.8, 30, 0), (96, 15, 2.0, 40, 3), (48, 7.5, 3.4, 9, 5)]
        default: [(144, 30, 1.7, 30, 0), (96, 15, 3.3, 43, 2), (48, 7.5, 3.0, 23, 6)]
        }
        for (index, depth) in depths.enumerated() {
            var c = context
            c.translateBy(x: size.width * landmark, y: size.height + depth.drop)
            c.scaleBy(x: depth.scale, y: -depth.scale)
            c.translateBy(x: -depth.at, y: 0)
            let painter = ScenicPainter(look: look, period: depth.period, height: depth.height)
            // Two lengths, since the land has to run on past either end.
            for lap in [-1.0, 0, 1] {
                let from = lap * depth.period, left = depth.at - size.width * landmark / depth.scale, right = left + size.width / depth.scale
                guard from < right, from + depth.period > left else { continue }
                var strip = c
                strip.translateBy(x: from, y: 0)
                strip.clip(to: Path(CGRect(x: 0, y: -8, width: depth.period, height: depth.height + 8)))
                switch index {
                case 0: painter.horizon(&strip)
                case 1: painter.middle(&strip)
                default: painter.roadside(&strip)
                }
            }
        }
    }
}
