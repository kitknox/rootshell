//
//  SSHTransportPreview.swift
//  rootshell
//
//  The preview above Settings → SSH Transport: a command typed over a slow
//  connection. The keys light up as they are pressed, so the wait for the
//  server, and what Typing Prediction does about it, can be seen.
//

import SwiftUI

struct SSHTransportPreview: View {
    @Setting(Settings.Connections.typingPrediction) private var prediction
    @Setting(Settings.Connections.typingPredictionUnderline) private var underline
    @Setting(Settings.Connections.healthMonitoring) private var health
    @Setting(Settings.Connections.hideNonPQKexWarning) private var hidesWarning

    var body: some View {
        PreviewSceneCard(
            values: SSHTransportSceneValues(prediction: prediction, underline: underline,
                                            health: health, warning: !hidesWarning).vector,
            height: 196,
            draw: SSHTransportScene.draw
        )
    }
}

nonisolated struct SSHTransportSceneValues: Equatable, Sendable {
    var prediction = 1.0
    var underline = 0.0
    var health = 1.0
    var warning = 1.0

    var vector: PreviewVector { PreviewVector([prediction, underline, health, warning]) }

    init(prediction: Bool, underline: Bool, health: Bool, warning: Bool) {
        self.prediction = prediction ? 1 : 0
        self.underline = underline ? 1 : 0
        self.health = health ? 1 : 0
        self.warning = warning ? 1 : 0
    }

    init(_ v: PreviewVector) {
        prediction = v[0]; underline = v[1]; health = v[2]; warning = v[3]
    }
}

nonisolated enum SSHTransportScene {
    private static let command = Array("uptime")
    /// Seconds from a key to its echo, which is what the tab says it is.
    private static let roundTrip = 0.64
    private static let period = 7.0
    private static let returnPress = press(command.count) + 0.25

    private static func press(_ index: Int) -> Double { 0.7 + 0.3 * Double(index) }

    static func draw(_ context: inout GraphicsContext, _ kit: PreviewKit, _ vector: PreviewVector) {
        let v = SSHTransportSceneValues(vector)
        // Reduce Motion: five keys pressed, three of them echoed.
        let now = kit.reduceMotion ? 2.1 : kit.time.truncatingRemainder(dividingBy: period)
        let k = kit.k
        kit.stage(&context)

        let width = min(kit.w - 28 * k, 440 * k)
        let window = CGRect(x: (kit.w - width) / 2, y: 12 * k, width: width, height: kit.h - 58 * k)
        let shape = kit.windowShell(&context, window, groundY: window.maxY + 5 * k)
        context.drawLayer { layer in
            layer.clip(to: shape)
            let barHeight = 28 * k
            layer.fill(Path(CGRect(x: window.minX, y: window.minY, width: window.width, height: barHeight)),
                       with: .color(kit.palette.chrome.color()))
            if kit.device.isMac {
                kit.trafficLights(&layer, center: CGPoint(x: window.minX + 14 * k, y: window.minY + barHeight / 2))
            }
            drawTab(&layer, kit, health: v.health, center: CGPoint(x: window.midX, y: window.minY + barHeight / 2))
            drawTerminal(&layer, kit, v, now: now, in: CGRect(x: window.minX + 12 * k, y: window.minY + barHeight + 9 * k,
                                                              width: window.width - 24 * k, height: window.height - barHeight - 18 * k))
        }
        kit.windowEdge(&context, shape)
        drawKeys(&context, kit, now: now, centerY: (window.maxY + kit.h) / 2 + 1 * k)
    }

    // MARK: Tab

    /// The tab, with the red mark a slow connection gets.
    private static func drawTab(_ context: inout GraphicsContext, _ kit: PreviewKit, health: Double, center: CGPoint) {
        let k = kit.k, p = kit.palette
        let title = context.resolve(Text(verbatim: "web-1").font(.system(size: 10.5 * k, weight: .medium)).foregroundColor(p.foreground.color()))
        let delay = context.resolve(Text(verbatim: "640ms").font(.system(size: 9 * k, design: .monospaced)).foregroundColor(p.foreground.color(0.8 * health)))
        let titleWidth = title.measure(in: kit.size).width
        let markWidth = (delay.measure(in: kit.size).width + 18 * k) * health
        let pill = CGRect(x: center.x - (titleWidth + markWidth) / 2 - 12 * k, y: center.y - 9 * k,
                          width: titleWidth + markWidth + 24 * k, height: 18 * k)
        kit.glass(&context, pill)
        context.draw(title, at: CGPoint(x: pill.minX + 12 * k, y: center.y), anchor: .leading)
        guard health > 0.01 else { return }
        let markX = pill.minX + 12 * k + titleWidth + 8 * k
        context.fill(kit.circle(CGPoint(x: markX + 3 * k, y: center.y), 3 * k), with: .color(.red.opacity(health)))
        context.draw(delay, at: CGPoint(x: markX + 10 * k, y: center.y), anchor: .leading)
    }

    // MARK: Terminal

    private static func drawTerminal(_ context: inout GraphicsContext, _ kit: PreviewKit, _ v: SSHTransportSceneValues,
                                     now: Double, in rect: CGRect) {
        let k = kit.k, p = kit.palette
        let font = Font.system(size: 11 * k, design: .monospaced)
        let line = 16 * k

        func text(_ string: String, _ color: PreviewRGB, opacity: Double = 1, bold: Bool = false, at point: CGPoint) {
            context.draw(Text(verbatim: string).font(bold ? font.bold() : font).foregroundColor(color.color(opacity)),
                         at: point, anchor: .topLeading)
        }

        // The banner opens and closes above the prompt.
        let bannerHeight = 2 * line + 8 * k
        if v.warning > 0.01 {
            let alpha = PreviewKit.ease(v.warning * 2 - 1)
            context.fill(Path(CGRect(x: rect.minX, y: rect.minY, width: 2.5 * k, height: 2 * line - 2 * k)),
                         with: .color(p.yellow.color(alpha)))
            text("WARNING: non-PQ key exchange", p.yellow, opacity: alpha, bold: true, at: CGPoint(x: rect.minX + 9 * k, y: rect.minY))
            text("See openssh.com/pq.html", p.foreground.mix(p.background, 0.25), opacity: alpha, at: CGPoint(x: rect.minX + 9 * k, y: rect.minY + line))
        }

        let cell = context.resolve(Text(verbatim: "MMMMMMMMMM").font(font)).measure(in: kit.size).width / 10
        let y = rect.minY + bannerHeight * v.warning
        let fade = kit.reduceMotion ? 1 : 1 - PreviewKit.ease((now - (period - 0.4)) / 0.3)
        text("$", p.green, at: CGPoint(x: rect.minX, y: y))

        let commandX = rect.minX + 2 * cell
        var shown = 0
        for (index, character) in command.enumerated() {
            let since = now - press(index)
            guard since >= 0 else { break }
            let echoed = since >= roundTrip
            let opacity = echoed ? 1 : v.prediction
            guard opacity > 0.01 else { break }
            let origin = CGPoint(x: commandX + Double(index) * cell, y: y)
            text(String(character), p.foreground, opacity: opacity * fade, at: origin)
            if !echoed, v.underline > 0.01 {
                context.fill(Path(CGRect(x: origin.x, y: y + 13.5 * k, width: cell, height: 1 * k)),
                             with: .color(p.foreground.color(v.underline * opacity)))
            }
            if opacity > 0.5 { shown = index + 1 }
        }

        let answered = now >= returnPress + roundTrip
        if answered {
            text("up 42 days, load 0.18", p.foreground, opacity: 0.85 * fade, at: CGPoint(x: rect.minX, y: y + line))
            text("$", p.green, opacity: fade, at: CGPoint(x: rect.minX, y: y + 2 * line))
        }
        let isTyping = now >= press(0) && !answered
        let cursorOn = kit.reduceMotion || isTyping || sin(kit.time * 5) > -0.2
        if cursorOn {
            context.fill(Path(CGRect(x: commandX + Double(answered ? 0 : shown) * cell, y: y + (answered ? 2 * line : 0),
                                     width: cell, height: 14 * k)),
                         with: .color(p.cursor.color(0.85 * fade)))
        }
    }

    // MARK: Keys

    /// The keys being pressed, lit the moment they go down.
    private static func drawKeys(_ context: inout GraphicsContext, _ kit: PreviewKit, now: Double, centerY: Double) {
        let k = kit.k, p = kit.palette
        let side = 24 * k, gap = 5 * k, returnWidth = 38 * k
        let ink: PreviewRGB = p.stageIsLight ? .black : .white
        var x = (kit.w - (Double(command.count) * (side + gap) + returnWidth)) / 2
        for index in 0...command.count {
            let isReturn = index == command.count
            let since = now - (isReturn ? returnPress : press(index))
            let lit = since < 0 ? 0 : 1 - PreviewKit.ease((since - 0.12) / 0.35)
            let rect = CGRect(x: x, y: centerY - side / 2 + 1.5 * k * lit, width: isReturn ? returnWidth : side, height: side)
            let shape = Path(roundedRect: rect, cornerRadius: 6 * k, style: .continuous)
            let cap = p.surface.mix(ink, p.stageIsLight ? 0.04 : 0.14).mix(p.accent, lit)
            context.fill(Path(roundedRect: rect.offsetBy(dx: 0, dy: 2 * k * (1 - lit)), cornerRadius: 6 * k, style: .continuous),
                         with: .color(.black.opacity(p.stageIsLight ? 0.18 : 0.4)))
            context.fill(shape, with: .color(cap.color()))
            context.stroke(shape, with: .color(ink.color(0.12)), lineWidth: 0.6 * k)
            let legend: PreviewRGB = cap.luminance > 0.45 ? .black : .white
            if isReturn {
                let glyph = context.resolve(Text(Image(systemName: "return")).font(.system(size: 11 * k, weight: .semibold))
                    .foregroundColor(legend.color(0.85)))
                context.draw(glyph, at: CGPoint(x: rect.midX, y: rect.midY))
            } else {
                kit.label(&context, String(command[index]), at: CGPoint(x: rect.midX, y: rect.midY), size: 12.5,
                          color: legend, opacity: 0.85)
            }
            x += rect.width + gap
        }
    }
}
