//
//  BatteryDriveRider.swift
//  rootshell
//
//  The companion from the theme's room, along for the Battery preview's ride.
//  The retriever rides with their head out of the window, so the ear and the
//  tongue are apart for the shader to stream in the wind. Everyone
//  else sits inside and looks out. The pace car's door sign shares the band.
//  Units are metres, y up.
//

import SwiftUI

nonisolated struct BatteryDriveRider {
    let look: ScenicLook

    func draw(_ c: inout GraphicsContext) {
        switch look.rider {
        case .none: break
        case .headOut: retriever(&c)
        case .lookingOut: sitter(&c)
        }
        roundel(&c)
    }

    /// The limit on the pace car's door.
    private func roundel(_ c: inout GraphicsContext) {
        let center = pt(1.50, 0.26)
        c.fill(disc(center.x, center.y, 0.225), with: .color(PreviewRGB(0.97, 0.97, 0.95).color()))
        c.stroke(disc(center.x, center.y, 0.200), with: .color(look.palette.red.mix(PreviewRGB(0.9, 0.1, 0.1), 0.5).color()), lineWidth: 0.050)
        var text = c
        text.translateBy(x: center.x, y: center.y)
        text.scaleBy(x: 0.01, y: -0.01)
        // The rate the battery saver holds redraws to, as a road sign gives it.
        text.draw(text.resolve(Text(verbatim: "30").font(.system(size: 23, weight: .heavy, design: .rounded)).foregroundColor(PreviewRGB(0.08, 0.08, 0.10).color())),
                  at: .zero, anchor: .center)
    }

    /// The room's own drawing of the cat, fox, or owl, sized for a car seat.
    private func sitter(_ c: inout GraphicsContext) {
        let painter = ThemeRoomPainter(state: ThemeRoomState(palette: look.palette, room: look.room), time: 1.2, reduceMotion: true,
                                       span: 0...360, ceiling: 0)
        var seat = c
        seat.clip(to: Path(CGRect(x: 0, y: 0, width: 0.6, height: 0.56)))
        seat.translateBy(x: 0.30, y: 0.02)
        // Metres to one of the room's units. The cat is already life size there.
        let scale = look.room.companion == .cat ? 0.0182 : 0.0135
        seat.scaleBy(x: scale, y: -scale)
        seat.translateBy(x: -270, y: -120)
        painter.drawCompanion(&seat)
    }

    // MARK: Retriever

    private func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
    private func disc(_ x: Double, _ y: Double, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }

    /// The portrait's side view, in three cells: head, ear, tongue. Their roots are where BatteryDrive.metal expects them.
    private func retriever(_ c: inout GraphicsContext) {
        let portrait = RetrieverPortrait(), scale = 0.00055
        func cell(_ left: Double, _ width: Double, at root: CGPoint, _ draw: (inout GraphicsContext) -> Void) {
            var local = c
            local.clip(to: Path(CGRect(x: left, y: 0, width: width, height: 0.56)))
            local.translateBy(x: root.x, y: root.y)
            local.scaleBy(x: scale, y: -scale)
            draw(&local)
        }
        // The portrait's own origin is its top left; its neck meets the sill 900 down, 560 across.
        cell(0, 0.60, at: pt(0.30 - 560 * scale, 900 * scale)) { portrait.drawProfile(&$0) }
        cell(0.60, 0.40, at: pt(0.93, 0.20)) { portrait.drawProfileEar(&$0) }
        cell(1.00, 0.24, at: pt(1.19, 0.10)) { portrait.drawProfileTongue(&$0) }
    }
}
