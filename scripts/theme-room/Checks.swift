// Scene regressions that a single successful frame won't catch.
import CoreGraphics
import Foundation

extension Render {
    static func checkRoom(_ state: ThemeRoomState, name: String, prior: ThemeRoomState) {
        // Family cues must survive changes to the name table and fallback seed.
        switch name {
        case "Catppuccin Mocha": precondition(state.room.feature == .mocha && state.room.view == .rain)
        case "Catppuccin Latte": precondition(state.room.feature == .latte && state.room.view == .sky)
        case "Catppuccin Frappe": precondition(state.room.feature == .frappe && state.room.view == .snow)
        case "Catppuccin Macchiato": precondition(state.room.feature == .macchiato && state.room.view == .city)
        case "TokyoNight Storm": precondition(state.room.feature == .tokyoStorm)
        case "TokyoNight Moon": precondition(state.room.feature == .tokyoMoon)
        case "Ollie", "rootshell AMOLED", "Nord Light", "Cyberpunk": precondition(state.room.companion == .dog)
        default: break
        }
        let whole = render(state)
        let band = render(state, band: 52)
        precondition(whole.width == 720 && whole.height > 0)
        precondition(band.width == whole.width && band.height == 104)
        checkBand(band, against: whole, name: name)

        let animated = render(state, time: 5.2)
        precondition(!CFEqual(whole.dataProvider!.data!, animated.dataProvider!.data!),
                     "Room stayed frozen for \(name)")

        // A press, a different clock and a pending repaint all have to give
        // exactly the same still when Reduce Motion is enabled.
        let still = render(state, reduceMotion: true)
        let pulse = ThemeRoomPulse(location: CGPoint(x: 250, y: 80), age: 0.25)
        let changed = render(state, from: prior, progress: 0.45, time: 800_000_000,
                             reduceMotion: true, pulse: pulse)
        precondition(CFEqual(still.dataProvider!.data!, changed.dataProvider!.data!),
                     "Motion leaked into the still for \(name)")
    }

    private static func checkBand(_ band: CGImage, against whole: CGImage, name: String) {
        let offset = ThemeRoomScene.bandOffset(size: phone, band: 52)
        let y0 = Int((offset * 2).rounded())
        precondition(y0 >= 0 && y0 + band.height <= whole.height)
        precondition(band.bitsPerPixel == 32 && whole.bitsPerPixel == 32 && band.bitmapInfo == whole.bitmapInfo)
        let a = whole.dataProvider!.data!, b = band.dataProvider!.data!
        let full = CFDataGetBytePtr(a)!, cut = CFDataGetBytePtr(b)!
        // Clipping a gradient, stroke or glyph can change its edge pixels.
        // Look for sustained high-contrast errors, such as a black monitor
        // turning white when its reflection disappears from the viewport.
        var mismatches = 0
        for y in 0..<band.height {
            let source = full.advanced(by: (y0 + y) * whole.bytesPerRow)
            let row = cut.advanced(by: y * band.bytesPerRow)
            for i in stride(from: 0, to: band.width * 4, by: 4) {
                if abs(Int(source[i]) - Int(row[i])) > 96 ||
                    abs(Int(source[i + 1]) - Int(row[i + 1])) > 96 ||
                    abs(Int(source[i + 2]) - Int(row[i + 2])) > 96 {
                    mismatches += 1
                }
            }
        }
        precondition(mismatches < 12, "Collapsed band drifted in \(name) at \(mismatches) pixels")
        withExtendedLifetime((a, b)) {}
    }
}
