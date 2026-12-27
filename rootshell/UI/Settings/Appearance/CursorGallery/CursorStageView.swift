//
//  CursorStageView.swift
//  rootshell
//
//  Draws a cursor stage script as a terminal in the user's theme and cursor
//  style, with the effect's ported shader running over it.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// MARK: - Look

/// Theme and cursor settings, resolved once per render.
struct CursorStageLook: Equatable {
    var background: PreviewRGB
    var foreground: PreviewRGB
    var palette: [PreviewRGB]
    var cursor: PreviewRGB
    var cursorText: PreviewRGB
    var cursorOpacity: Double
    var style: CursorStyle
    /// Ghostty's pixel adjustments.
    var thickness: Int
    var height: Int
    var roundness = 0.0
    var line = false
    var shadow = false
    var matchesText = false
    var autoContrast = false
    var auroraA: PreviewRGB
    var auroraB: PreviewRGB

    var aurora: (PreviewRGB, PreviewRGB) { (auroraA, auroraB) }
    var isLight: Bool { background.luminance > 0.5 }

    /// The drawn cursor. Its rect is also what Ghostty hands its shaders.
    func cursorShape(in cell: CGRect, displayScale: CGFloat) -> CursorStageShape {
        CursorStageShape(style: style, cell: cell, roundness: roundness, thickness: thickness, height: height,
                         displayScale: displayScale)
    }

    /// Closer to the background than this, a cursor color is hard to find.
    static let minContrast = 1.8

    /// The cursor's color on a cell with `ink` text, and that of the text it covers.
    func cursorColors(on ink: PreviewRGB) -> (cursor: PreviewRGB, text: PreviewRGB) {
        let wanted = matchesText ? ink : cursor
        guard autoContrast, wanted.contrast(with: background) < Self.minContrast else { return (wanted, cursorText) }
        if ink.contrast(with: background) >= Self.minContrast { return (ink, background) }
        return (background.luminance > 0.5 ? .black : .white, background)
    }

    func ink(_ ink: CursorStageInk) -> PreviewRGB {
        switch ink {
        case .foreground: foreground
        case .dim: palette.count > 8 ? palette[8].mix(background, 0.15) : foreground.mix(background, 0.5)
        case .palette(let index): index < palette.count ? palette[index] : foreground
        }
    }

    init(background: PreviewRGB, foreground: PreviewRGB, palette: [PreviewRGB], cursor: PreviewRGB,
         style: CursorStyle, auroraA: PreviewRGB, auroraB: PreviewRGB) {
        self.background = background
        self.foreground = foreground
        self.palette = palette
        self.cursor = cursor
        cursorText = background
        cursorOpacity = 1
        self.style = style
        thickness = 0
        height = 0
        self.auroraA = auroraA
        self.auroraB = auroraB
    }
}

// MARK: - Layout

/// The cell grid a script fills at a given size.
struct CursorStageLayout {
    let origin: CGPoint
    let cell: CGSize
    let fontSize: CGFloat
    let columns: Int
    /// Rows on screen; a mode line script fills spare height with vim's `~` rows.
    let rows: Int

    /// SF Mono's advance per point of font size.
    static let advance: CGFloat = {
        #if canImport(UIKit)
        let font = UIFont.monospacedSystemFont(ofSize: 100, weight: .regular)
        #else
        let font = NSFont.monospacedSystemFont(ofSize: 100, weight: .regular)
        #endif
        return ("M" as NSString).size(withAttributes: [.font: font]).width / 100
    }()

    static let lineHeight: CGFloat = 1.38

    init(size: CGSize, script: CursorStageScript, inset: CGFloat) {
        let width = max(size.width - inset * 2, 1)
        let height = max(size.height - inset * 2, 1)
        var fontSize = height / CGFloat(script.rows) / Self.lineHeight
        // Narrow stages shrink the type until the script's widest line fits.
        fontSize = min(fontSize, width / CGFloat(script.minColumns) / Self.advance)
        let cell = CGSize(width: fontSize * Self.advance, height: fontSize * Self.lineHeight)
        self.fontSize = fontSize
        self.cell = cell
        columns = Int(width / cell.width)
        rows = script.statusLine ? max(script.rows, Int((size.height - inset) / cell.height)) : script.rows
        let used = CGFloat(rows) * cell.height
        // A mode line sits on the bottom edge, as in vim; other scripts center.
        let top = script.statusLine ? size.height - used : inset + max(0, (height - used) / 2)
        origin = CGPoint(x: inset, y: top)
    }

    func rect(_ cell: CursorStageCell) -> CGRect {
        CGRect(x: origin.x + CGFloat(cell.col) * self.cell.width,
               y: origin.y + CGFloat(cell.row) * self.cell.height,
               width: self.cell.width, height: self.cell.height)
    }

    func cell(at point: CGPoint, script: CursorStageScript) -> CursorStageCell {
        let rows = script.rows - (script.statusLine ? 1 : 0)
        let row = Int(((point.y - origin.y) / cell.height).rounded(.down))
        let col = Int(((point.x - origin.x) / cell.width).rounded(.down))
        return CursorStageCell(row: min(max(row, 0), rows - 1),
                               col: min(max(col, script.gutter), max(columns - 1, script.gutter)))
    }
}

// MARK: - Terminal

/// One frame of a stage: text, cursor and the effect shader.
struct CursorStageTerminal: View {
    let script: CursorStageScript
    let look: CursorStageLook
    let effect: CursorEffect
    let frame: CursorStageFrame
    let time: Double
    let size: CGSize
    var inset: CGFloat = 8

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let layout = CursorStageLayout(size: size, script: script, inset: inset)
        let font = Font.system(size: layout.fontSize, design: .monospaced)
        let shape = look.cursorShape(in: layout.rect(frame.cell), displayScale: displayScale)
        let previousRect = look.cursorShape(in: layout.rect(frame.previous), displayScale: displayScale).rect
        let glyph = character(at: frame.cell, layout: layout)
        let colors = look.cursorColors(on: look.ink(glyph?.ink ?? .foreground))

        ZStack(alignment: .topLeading) {
            look.background.color()
            if look.line {
                Rectangle()
                    .fill((colors.cursor.contrast(with: look.background) < CursorStageLook.minContrast
                        ? look.foreground : colors.cursor).color(0.09))
                    .frame(width: size.width, height: layout.cell.height)
                    .offset(y: layout.rect(frame.cell).minY)
            }
            if script.statusLine { statusBar(layout) }
            if look.shadow { CursorStageShadow(shape: shape, cursor: colors.cursor, opacity: look.cursorOpacity) }
            ForEach(Array(visibleRuns(layout).enumerated()), id: \.offset) { _, run in
                cellText(run.text, ink: look.ink(run.ink), at: CursorStageCell(row: run.row, col: run.col),
                         layout: layout, font: run.bold ? font.weight(.bold) : font)
            }
            shape.path.fill(colors.cursor.color(look.cursorOpacity))
            if look.style == .block, let glyph {
                cellText(glyph.text, ink: colors.text, at: frame.cell, layout: layout,
                         font: glyph.bold ? font.weight(.bold) : font)
                    // Only where a rounded cursor covers it.
                    .mask(alignment: .topLeading) { shape.path }
            }
        }
        .frame(width: size.width, height: size.height)
        .layerEffect(
            CursorStageShader.trail(effect: effect, size: size, cellHeight: layout.cell.height, scale: displayScale, time: time,
                                    change: frame.change, current: shape.rect, previous: previousRect,
                                    radius: shape.radius, cursorColor: colors.cursor, look: look),
            maxSampleOffset: .zero,
            isEnabled: effect != .none
        )
    }

    // MARK: Text

    private struct DrawnRun {
        let row: Int, col: Int
        let text: String
        let ink: CursorStageInk
        var bold = false
    }

    private func visibleRuns(_ layout: CursorStageLayout) -> [DrawnRun] {
        var runs = script.runs.map { DrawnRun(row: $0.row, col: $0.col, text: $0.text, ink: $0.ink) }
        if let typing = script.typing, frame.typed > 0 {
            runs.append(DrawnRun(row: typing.row, col: typing.col, text: String(typing.text.prefix(frame.typed)),
                                 ink: typing.ink))
        }
        if script.statusLine {
            for row in (script.rows - 1)..<(layout.rows - 1) {
                runs.append(DrawnRun(row: row, col: 0, text: "~", ink: .palette(4)))
            }
            runs += statusRuns(layout)
        }
        return runs
    }

    private func statusRuns(_ layout: CursorStageLayout) -> [DrawnRun] {
        let row = layout.rows - 1
        let mode = frame.insert ? " INSERT " : " NORMAL "
        let position = "\(frame.cell.row + 1):\(max(frame.cell.col - script.gutter, 0) + 1)"
        let positionCol = max(layout.columns - position.count - 1, 0)
        var runs = [
            DrawnRun(row: row, col: 0, text: mode, ink: .foreground, bold: true),
            DrawnRun(row: row, col: mode.count + 1, text: script.fileName, ink: .foreground),
            DrawnRun(row: row, col: positionCol, text: position, ink: .foreground),
        ]
        if !frame.keys.isEmpty {
            runs.append(DrawnRun(row: row, col: max(positionCol - 6, mode.count + script.fileName.count + 2),
                                 text: frame.keys, ink: .palette(3)))
        }
        return runs
    }

    @ViewBuilder
    private func statusBar(_ layout: CursorStageLayout) -> some View {
        let row = CGFloat(layout.rows - 1)
        let y = layout.origin.y + row * layout.cell.height
        let pill = frame.insert ? look.ink(.palette(2)) : look.ink(.palette(4))
        let modeWidth = CGFloat(8) * layout.cell.width
        Rectangle()
            .fill(look.foreground.mix(look.background, 0.88).color())
            .frame(width: size.width, height: layout.cell.height)
            .offset(y: y)
        Rectangle()
            .fill(pill.color())
            .frame(width: layout.origin.x + modeWidth, height: layout.cell.height)
            .offset(y: y)
    }

    private func cellText(_ text: String, ink: PreviewRGB, at cell: CursorStageCell,
                          layout: CursorStageLayout, font: Font) -> some View {
        let rect = layout.rect(cell)
        // The mode pill's label reads in the background color.
        let isModeLabel = script.statusLine && cell.row == layout.rows - 1 && cell.col == 0
        return Text(verbatim: text)
            .font(font)
            .foregroundStyle((isModeLabel ? look.background : ink).color())
            .lineLimit(1)
            .fixedSize()
            .frame(height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }

    /// The character under `cell`, for the block cursor's inverted glyph.
    private func character(at cell: CursorStageCell, layout: CursorStageLayout)
        -> (text: String, bold: Bool, ink: CursorStageInk)? {
        for run in visibleRuns(layout).reversed() where run.row == cell.row {
            let offset = cell.col - run.col
            guard offset >= 0, offset < run.text.count else { continue }
            let index = run.text.index(run.text.startIndex, offsetBy: offset)
            let character = String(run.text[index])
            return character == " " ? nil : (character, run.bold, run.ink)
        }
        return nil
    }
}

// MARK: - Shader

enum CursorStageShader {
    /// Replaced by offscreen renders that load their own metallib.
    static var library = ShaderLibrary.default

    /// Rows in the terminal the shaders are tuned for; sets the virtual iResolution.
    static let terminalRows: CGFloat = 40

    static func trail(effect: CursorEffect, size: CGSize, cellHeight: CGFloat, scale: CGFloat, time: Double,
                      change: Double, current: CGRect, previous: CGRect, radius: CGFloat,
                      cursorColor: PreviewRGB, look: CursorStageLook, overlay: Bool = false) -> Shader {
        func rect(_ r: CGRect) -> Shader.Argument {
            .float4(r.minX * scale, (size.height - r.minY) * scale, r.width * scale, r.height * scale)
        }
        func color(_ rgb: PreviewRGB, alpha: Double = 1) -> Shader.Argument {
            .float4(rgb.r, rgb.g, rgb.b, alpha)
        }
        let function = overlay ? library.paneCursorTrail : library.cursorTrail
        return function(
            .float(effect.shaderIndex),
            .float4(size.height * scale, scale, (overlay ? size.height : max(size.height, cellHeight * terminalRows)) * scale,
                    radius * scale),
            .float2(Float(time), Float(change)),
            rect(current),
            rect(previous),
            // Ghostty's cursor color carries the cursor opacity in its alpha.
            color(cursorColor, alpha: look.cursorOpacity),
            color(look.auroraA),
            color(look.auroraB)
        )
    }
}

// MARK: - Playback

/// Frames only while a trail can be on screen, then one per scripted change.
nonisolated struct CursorStageSchedule: TimelineSchedule {
    let clock: CursorStageClock
    let path: CursorStagePath
    /// Stage seconds a move keeps the stage animating.
    let active: Double

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var time = clock.time(at: startDate)
        let step = max(clock.speed, 0.05) / 60
        let clock = clock, path = path, active = active
        let dense = mode == .normal
        return AnyIterator {
            let current = time
            if dense, current - path.lastMove(atOrBefore: current) < active {
                time = current + step
            } else {
                time = path.nextEvent(after: current)
            }
            return clock.date(at: current)
        }
    }
}

/// Plays a path on a clock, handing each frame's stage time to `content`.
struct CursorStagePlayer<Content: View>: View {
    let path: CursorStagePath
    let clock: CursorStageClock
    let effect: CursorEffect
    /// Stage seconds to hold a still at instead of playing.
    var still: Double?
    @ViewBuilder let content: (Double, CursorStageFrame) -> Content

    private var revision: [Double] {
        [clock.anchor.timeIntervalSinceReferenceDate, clock.speed, clock.base, path.start,
         path.detour?.at ?? -1, effect.trailDuration]
    }

    var body: some View {
        if let still {
            content(still, path.frame(at: still))
        } else {
            let schedule = CursorStageSchedule(clock: clock, path: path,
                                               active: effect.trailDuration + 0.12)
            TimelineView(schedule) { context in
                let time = clock.time(at: context.date)
                content(time, path.frame(at: time))
            }
            // A new clock or path starts a new schedule.
            .id(revision)
        }
    }
}
