//
//  KeyRepeatArt.swift
//  rootshell
//
//  The flat artwork the Key Repeat scene is textured from. It is drawn into
//  the layer the shader replaces: the terminal that goes on the screen, the
//  keycaps' faces with their legends, and the legends alone as a mask for
//  the light that shines through them.
//

import SwiftUI

/// Where each sheet of artwork sits in the card.
nonisolated struct KeyRepeatArtLayout: Equatable, Sendable {
    let terminal: CGRect
    let caps: CGRect
    let legends: CGRect

    init(size: CGSize) {
        terminal = CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.5)
        caps = CGRect(x: 0, y: size.height * 0.5, width: size.width, height: size.height * 0.25)
        legends = CGRect(x: 0, y: size.height * 0.75, width: size.width, height: size.height * 0.25)
    }
}

nonisolated struct KeyRepeatArt {
    let size: CGSize
    let frame: KeyRepeatFrame
    let rig: KeyRepeatRig
    let palette: KeyRepeatPalette
    let time: Double
    let reduceMotion: Bool

    private var layout: KeyRepeatArtLayout { KeyRepeatArtLayout(size: size) }
    private var night: Bool { !palette.isLight }
    private var k: Double { min(size.width / KeyRepeatCamera.designWidth, size.height / KeyRepeatCamera.designHeight) }

    func draw(_ context: inout GraphicsContext) {
        terminal(&context, in: layout.terminal)
        caps(&context, in: layout.caps, mask: false)
        caps(&context, in: layout.legends, mask: true)
    }

    // MARK: Keycaps

    private struct CapColors {
        var face: PreviewRGB
        var legend: PreviewRGB
    }

    private func capColors(_ key: KeyRepeatKey) -> CapColors {
        let p = palette
        switch rig {
        case .custom:
            // The theme as a keycap set: quiet alphas, tinted modifiers, two loud accents.
            switch key.role {
            case .alpha, .space:
                return CapColors(face: night ? p.background.mix(p.foreground, 0.2) : p.background.mix(.white, 0.45), legend: p.foreground)
            case .modifier:
                return CapColors(face: night ? p.background.mix(p.blue, 0.4).mix(.black, 0.06) : p.foreground.mix(p.background, 0.58).mix(p.blue, 0.12),
                                 legend: night ? p.foreground : p.background.mix(.white, 0.5))
            case .accent:
                let color = key.legend == "esc" ? p.red : p.green
                return CapColors(face: night ? color.mix(.black, 0.1) : color.mix(.white, 0.08), legend: night ? p.background.mix(.black, 0.3) : .white)
            }
        case .gamer:
            return CapColors(face: PreviewRGB(0.1, 0.105, 0.125), legend: PreviewRGB(0.42, 0.43, 0.47))
        case .lowProfile:
            return night ? CapColors(face: PreviewRGB(0.2, 0.21, 0.23), legend: PreviewRGB(0.9, 0.91, 0.93))
                         : CapColors(face: PreviewRGB(0.96, 0.96, 0.97), legend: PreviewRGB(0.34, 0.35, 0.38))
        case .laptop:
            return CapColors(face: PreviewRGB(0.11, 0.11, 0.125), legend: PreviewRGB(0.9, 0.9, 0.92))
        case .retro:
            switch key.role {
            case .alpha, .space: return CapColors(face: PreviewRGB(0.93, 0.9, 0.82), legend: PreviewRGB(0.2, 0.19, 0.17))
            case .modifier, .accent: return CapColors(face: PreviewRGB(0.66, 0.63, 0.57), legend: PreviewRGB(0.16, 0.15, 0.14))
            }
        }
    }

    /// The board laid flat: one cell a key, far row at the top. The shader looks a cap's face up here by where it is on the board.
    private func caps(_ context: inout GraphicsContext, in rect: CGRect, mask: Bool) {
        let unitX = rect.width / KeyRepeatKeyboard.columns, unitY = rect.height / Double(KeyRepeatKeyboard.rows)
        context.fill(Path(rect), with: .color(.black))
        for key in KeyRepeatKeyboard.keys {
            let colors = capColors(key)
            let cell = CGRect(x: rect.minX + key.x * unitX, y: rect.minY + Double(key.row) * unitY, width: key.width * unitX, height: unitY)
            if !mask { context.fill(Path(cell), with: .color(colors.face.color())) }
            guard key.role != .space else { continue }
            // Lettered at a fixed size, then stretched to the cell, since the sheet is wider than it is tall.
            var flat = context
            flat.translateBy(x: cell.midX, y: cell.midY)
            flat.scaleBy(x: unitX / 24, y: unitY / 24)
            let isWord = key.legend.count > 1
            let resolved = flat.resolve(Text(verbatim: key.legend)
                .font(.system(size: isWord ? 6.4 : 10.5, weight: .semibold, design: .rounded))
                .foregroundColor(mask ? .white : colors.legend.color(0.9)))
            flat.draw(resolved, at: .zero, anchor: .center)
        }
    }

    // MARK: Terminal

    private func strike(_ duration: Double) -> Double {
        let age = frame.strikeAge
        guard age >= 0, age < duration else { return 0 }
        return 1 - age / duration
    }

    /// The terminal on the screen: scrollback, the line being typed, and a status bar with the two settings.
    private func terminal(_ context: inout GraphicsContext, in glass: CGRect) {
        let p = palette
        context.fill(Path(glass), with: .color(p.background.color()))
        var screen = context
        screen.clip(to: Path(glass))

        let size = 10.4 * k
        let font = Font.system(size: size, weight: .medium, design: .monospaced)
        let advance = screen.resolve(Text(verbatim: "M").font(font)).measure(in: CGSize(width: 100, height: 100)).width
        let rowHeight = size * 1.42
        // The screen is wider than the view of it: keep the text where the camera looks.
        let left = glass.minX + glass.width * 0.05, right = glass.maxX - glass.width * 0.05
        let columns = max(8, Int((right - left) / advance))
        let statusHeight = rowHeight * 1.12
        let statusTop = glass.maxY - statusHeight - rowHeight * 0.3

        func draw(_ runs: [(String, PreviewRGB, Double)], row: Double) {
            var x = left
            for (string, color, opacity) in runs where !string.isEmpty {
                let resolved = screen.resolve(Text(verbatim: string).font(font).foregroundColor(color.color(opacity)))
                screen.draw(resolved, at: CGPoint(x: x, y: row), anchor: .leading)
                x += Double(string.count) * advance
            }
        }

        // The line being typed wraps like a real one; its last rows sit just above the status bar.
        let prompt = "❯ "
        let cells = Array(prompt).map(String.init) + frame.text
        let rowCount = max(1, (cells.count + 1 + columns - 1) / columns)
        let shown = min(rowCount, 3)
        let firstRow = rowCount - shown
        let inputBottom = statusTop - rowHeight * 0.78
        for line in 0..<shown {
            let index = firstRow + line
            let start = index * columns
            guard start <= cells.count else { continue }
            let slice = cells[start..<min(cells.count, start + columns)]
            let y = inputBottom - Double(shown - 1 - line) * rowHeight
            if index == 0 {
                draw([(prompt, p.green, 1), (slice.dropFirst(prompt.count).joined(), p.foreground, 1)], row: y)
            } else {
                draw([(slice.joined(), p.foreground, 1)], row: y)
            }
        }
        // The cursor, and a flash on the cell a character just landed in.
        let cursorCell = frame.cursor + prompt.count
        let cursorRow = cursorCell / columns - firstRow
        if cursorRow >= 0, cursorRow < shown {
            let y = inputBottom - Double(shown - 1 - cursorRow) * rowHeight
            let x = left + Double(cursorCell % columns) * advance
            let solid = reduceMotion || frame.held != nil || frame.strikeAge < 0.6 || time.truncatingRemainder(dividingBy: 1.1) < 0.6
            if solid {
                screen.fill(Path(CGRect(x: x, y: y - size * 0.62, width: advance, height: size * 1.24)), with: .color(p.cursor.color(0.95)))
                if frame.cursor < frame.text.count {
                    let under = screen.resolve(Text(verbatim: frame.text[frame.cursor]).font(font).foregroundColor(p.background.color()))
                    screen.draw(under, at: CGPoint(x: x, y: y), anchor: .leading)
                }
            }
            let flash = reduceMotion ? 0 : strike(0.14)
            if flash > 0 {
                let center = CGPoint(x: x - advance * 0.5, y: y)
                let radius = size * 1.6
                screen.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                            with: .radialGradient(Gradient(colors: [p.cursor.color(0.4 * flash), p.cursor.color(0)]),
                                                  center: center, startRadius: 0, endRadius: radius))
            }
        }

        // Scrollback above, dimmer the older it is.
        var y = inputBottom - Double(shown) * rowHeight
        var age = 0.0
        for line in frame.history.reversed() {
            guard y > glass.minY - rowHeight else { break }
            let fade = max(0.35, 0.8 - age * 0.12)
            switch line {
            case .command(let command):
                draw([(prompt, p.green, fade), (String(command.prefix(columns - 2)), p.foreground, fade)], row: y)
            case .output(let output):
                draw([(String(output.prefix(columns)), p.dim, fade + 0.1)], row: y)
            }
            y -= rowHeight
            age += 1
        }

        statusBar(&screen, rect: CGRect(x: glass.minX, y: statusTop, width: glass.width, height: statusHeight),
                  left: left, right: right, size: size * 0.86)
    }

    /// A status bar in the terminal's own idiom: the delay, the rate, and a trace of the characters just sent.
    private func statusBar(_ screen: inout GraphicsContext, rect: CGRect, left: Double, right: Double, size: Double) {
        let p = palette
        let timing = frame.timing
        screen.fill(Path(rect), with: .color(p.background.mix(p.foreground, night ? 0.1 : 0.08).color()))
        let font = Font.system(size: size, weight: .semibold, design: .monospaced).monospacedDigit()
        let y = rect.midY
        var x = left

        func segment(_ symbol: String, _ value: String, fill: PreviewRGB?, ink: PreviewRGB) {
            let label = screen.resolve(Text("\(Image(systemName: symbol)) \(Text(verbatim: value))").font(font).foregroundColor(ink.color()))
            let width = label.measure(in: CGSize(width: 400, height: 100)).width + size * 1.5
            let box = CGRect(x: x, y: rect.minY, width: width, height: rect.height)
            if let fill {
                screen.fill(Path(box), with: .color(fill.color()))
                // A chevron end, as status lines draw them.
                var tip = Path()
                tip.move(to: CGPoint(x: box.maxX, y: box.minY))
                tip.addLine(to: CGPoint(x: box.maxX + rect.height * 0.36, y: box.midY))
                tip.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                tip.closeSubpath()
                screen.fill(tip, with: .color(fill.color()))
            }
            screen.draw(label, at: CGPoint(x: box.minX + size * 0.75, y: y), anchor: .leading)
            x = box.maxX + rect.height * 0.36
        }

        guard timing.isEnabled else {
            segment("repeat", "–", fill: p.dim.mix(p.background, 0.4), ink: p.background)
            return
        }
        // The delay's segment fills while a key waits to repeat.
        let waiting = frame.held != nil && !frame.isRepeating && !reduceMotion
        let delayStart = x
        segment("timer", "\(Int((timing.delay * 1000).rounded())) ms", fill: p.blue.mix(p.background, night ? 0.1 : 0), ink: p.background)
        if waiting {
            let progress = min(1, frame.heldFor / max(timing.delay, 0.01))
            screen.fill(Path(CGRect(x: delayStart, y: rect.maxY - 1.6 * k, width: (x - delayStart - rect.height * 0.36) * progress, height: 1.6 * k)),
                        with: .color(p.foreground.color(0.9)))
        }
        let rate = timing.rate
        let rateText = rate >= 9.95 ? "\(Int(rate.rounded()))" : String(format: "%.1f", rate)
        segment("repeat", "\(rateText)/s", fill: nil, ink: frame.isRepeating ? p.foreground : p.dim)

        // The trace: one tick per character, sliding left at a steady speed, so its spacing is the timing.
        let traceLeft = max(x + size, right - 150 * k)
        guard right - traceLeft > 30 * k, !reduceMotion else { return }
        let speed = 95 * k
        for pulse in frame.pulses {
            let px = right - (frame.now - pulse.time) * speed
            guard px > traceLeft else { continue }
            let fade = min(1, (px - traceLeft) / (24 * k))
            let tall = pulse.isFirst ? rect.height * 0.62 : rect.height * 0.36
            screen.fill(Path(roundedRect: CGRect(x: px - 0.6 * k, y: y - tall / 2, width: 1.2 * k, height: tall), cornerRadius: 0.6 * k),
                        with: .color((pulse.isFirst ? p.yellow : p.green).color(fade)))
        }
        screen.fill(Path(CGRect(x: right - 0.5 * k, y: rect.minY + rect.height * 0.2, width: 1 * k, height: rect.height * 0.6)),
                    with: .color(p.dim.color(0.7)))
    }
}
