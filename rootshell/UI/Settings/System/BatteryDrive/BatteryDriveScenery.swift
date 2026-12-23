//
//  BatteryDriveScenery.swift
//  rootshell
//
//  The world beside the Battery preview's road, painted once per theme into
//  three strips that repeat end to end: the horizon, the middle distance, and
//  the roadside. They show the places the theme's room looks out on, in the
//  same colors. Units are metres, with y up from the ground.
//

import SwiftUI

nonisolated struct BatteryDriveScenery {
    let look: ScenicLook

    /// Must match `strips` in BatteryDrive.metal, which places them beside the road.
    private struct Strip {
        let period: Double
        let height: Double
        let rows: ClosedRange<Double>
    }

    private static let strips = [
        Strip(period: 144, height: 30, rows: 0...0.36),
        Strip(period: 96, height: 15, rows: 0.36...0.64),
        Strip(period: 48, height: 7.5, rows: 0.64...0.9),
    ]
    private static let atlasSize = CGSize(width: 2560, height: 1400)

    /// All three strips in one image, since a shader takes only one.
    @MainActor
    static func atlas(for look: ScenicLook) -> Image? {
        let renderer = ImageRenderer(content: Canvas { context, size in
            BatteryDriveScenery(look: look).draw(&context, size: size)
        }.frame(width: atlasSize.width, height: atlasSize.height))
        renderer.scale = 1
        return renderer.cgImage.map { Image(decorative: $0, scale: 1) }
    }

    func draw(_ context: inout GraphicsContext, size: CGSize) {
        for (index, strip) in Self.strips.enumerated() {
            var c = context
            let top = strip.rows.lowerBound * size.height, bottom = strip.rows.upperBound * size.height
            c.clip(to: Path(CGRect(x: 0, y: top, width: size.width, height: bottom - top)))
            c.translateBy(x: 0, y: bottom)
            c.scaleBy(x: size.width / strip.period, y: -(bottom - top) / strip.height)
            let painter = ScenicPainter(look: look, period: strip.period, height: strip.height)
            switch index {
            case 0: painter.horizon(&c)
            case 1: painter.middle(&c)
            default: painter.roadside(&c)
            }
        }
        // Whoever is along for the ride, at 250 pixels to the metre.
        var c = context
        c.clip(to: Path(CGRect(x: 0, y: size.height * 0.9, width: size.width, height: size.height * 0.1)))
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: size.width / 10.24, y: -size.height * 0.1 / 0.56)
        BatteryDriveRider(look: look).draw(&c)
    }
}
