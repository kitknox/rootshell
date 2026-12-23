//
//  ThemeRoomScene.swift
//  rootshell
//
//  The room at the top of Settings → Theme, painted in a theme's colors and
//  furnished from its name. Changing themes runs a paint roller across the
//  room. Each fixture catches a little of its momentum as it passes.
//

import SwiftUI

// MARK: - Palette

nonisolated struct ThemeRoomPalette: Equatable, Sendable {
    let background: PreviewRGB
    let foreground: PreviewRGB
    let cursor: PreviewRGB
    let ansi: [PreviewRGB]
    let isLight: Bool

    init(background: String, foreground: String, cursor: String, palette: [String]) {
        let bg = PreviewRGB(hex: background) ?? PreviewRGB(0.12, 0.12, 0.18)
        let fg = PreviewRGB(hex: foreground) ?? PreviewRGB(0.8, 0.84, 0.96)
        let fallback = [PreviewRGB(0.2, 0.2, 0.24), PreviewRGB(0.95, 0.45, 0.5), PreviewRGB(0.55, 0.85, 0.55),
                        PreviewRGB(0.98, 0.82, 0.5), PreviewRGB(0.5, 0.65, 0.98), PreviewRGB(0.85, 0.55, 0.95),
                        PreviewRGB(0.5, 0.85, 0.85), PreviewRGB(0.85, 0.85, 0.85)]
        self.background = bg
        self.foreground = fg
        self.cursor = PreviewRGB(hex: cursor) ?? fg
        self.ansi = (0..<8).map { index in
            index < palette.count ? (PreviewRGB(hex: palette[index]) ?? fallback[index]) : fallback[index]
        }
        self.isLight = bg.luminance > 0.5
    }

    var red: PreviewRGB { ansi[1] }
    var green: PreviewRGB { ansi[2] }
    var yellow: PreviewRGB { ansi[3] }
    var blue: PreviewRGB { ansi[4] }
    var magenta: PreviewRGB { ansi[5] }
    var cyan: PreviewRGB { ansi[6] }

    /// A step away from the wall, for trim and frames.
    var trim: PreviewRGB { isLight ? background.mix(.black, 0.12) : background.mix(foreground, 0.16) }
    var wood: PreviewRGB {
        yellow.mix(red, 0.35).mix(PreviewRGB(0.45, 0.3, 0.2), 0.5).mix(.black, isLight ? 0.05 : 0.3)
    }
}

/// One theme's room: its colors and its furnishings.
nonisolated struct ThemeRoomState: Equatable, Sendable {
    let palette: ThemeRoomPalette
    let room: ThemeRoom
    /// The land outside, and the dog's portrait where a dog lives, once they have been painted.
    private(set) var outlook: ThemeRoomOutlook?
    private(set) var portrait: RetrieverPortrait.Picture?
    /// The room as it last looked, while another is painted over it.
    var still: Image?

    init(palette: ThemeRoomPalette, room: ThemeRoom) {
        self.palette = palette
        self.room = room
    }

    /// Paints what is too costly to draw every frame. Never from inside a view's body.
    @MainActor
    func painted() -> ThemeRoomState {
        var state = self
        state.outlook = ThemeRoomOutlook(self)
        state.portrait = room.companion == .dog ? RetrieverPortrait.picture : nil
        return state
    }

    static func == (a: Self, b: Self) -> Bool { a.palette == b.palette && a.room == b.room }
}

// MARK: - Scene

nonisolated enum ThemeRoomScene {
    static let designWidth = 360.0
    static let designHeight = 150.0
    static let floorY = 113.0

    /// The wall art hanging above the sofa.
    static let artFrame = CGRect(x: 70, y: 24, width: 52, height: 40)
    /// The window's glass, inside its sash.
    static let windowGlass = CGRect(x: 208, y: 20, width: 80, height: 62)
    /// The header's theme name chip covers this much of the top-leading corner.
    static let chipClearance = CGSize(width: 180, height: 44)
    /// The art's top edge, picture frame included.
    private static let artTop = artFrame.minY - 6

    /// Keep the entire set in frame, including the corner shelf and table.
    /// Shrinks further when that would hang the wall art under the name chip.
    static func scale(for size: CGSize) -> Double {
        let k = min(size.width / designWidth, size.height / designHeight)
        let extra = (size.width / k - designWidth) / 2
        let artX = (artFrame.minX + extra) * k
        let artY = size.height - (designHeight - artTop) * k
        guard artX < chipClearance.width, artY < chipClearance.height else { return k }
        return max(0.1, min(k, (size.height - chipClearance.height) / (designHeight - artTop)))
    }

    /// Leave space for the chip and the string of lights above the picture rail.
    static func heightClearingChip(width: Double) -> Double {
        width / designWidth * designHeight + 34
    }

    /// How far to shift a frame of `size` up so a band of `band` points shows
    /// the middle of the room: the window, the art, and the top of the sofa.
    static func bandOffset(size: CGSize, band: Double) -> Double {
        guard size.width > 1, size.height > 1 else { return 0 }
        let k = scale(for: size)
        let focus = size.height - (designHeight - 62) * k
        return min(max(focus - band / 2, 0), size.height - band)
    }
}

/// A frame is a function of elapsed time. Interruptions can speed up the current
/// stroke without rewinding it or building a queue of rooms to visit.
nonisolated struct ThemeRoomTransition {
    static let duration = 1.12
    static let handoff = 0.18
    static let strokeEnd = 0.84

    struct Frame {
        let from: ThemeRoomState?
        let to: ThemeRoomState
        let progress: Double
    }

    private var finishing: Frame?
    private var handoffDuration = 0.0
    private var from: ThemeRoomState?
    private(set) var target: ThemeRoomState
    private var start = Date.distantPast

    init(_ initial: ThemeRoomState) {
        target = initial
    }

    func frame(at date: Date) -> Frame {
        let elapsed = date.timeIntervalSince(start)
        if elapsed < 0, let finishing {
            let remaining = Self.strokeEnd - finishing.progress
            let progress = Self.strokeEnd - remaining * min(1, -elapsed / handoffDuration)
            return Frame(from: finishing.from, to: finishing.to, progress: progress)
        }
        if elapsed >= Self.duration || from == target { return Frame(from: nil, to: target, progress: 1) }
        return Frame(from: from, to: target, progress: min(1, max(0, elapsed / Self.duration)))
    }

    /// `leaving` gets the room being painted over, to be held as it stands.
    mutating func select(_ next: ThemeRoomState, at date: Date, leaving: (ThemeRoomState) -> ThemeRoomState) {
        guard next != target else { return }
        let visible = frame(at: date)
        target = next
        // While finishing a stroke, only replace the pending destination.
        if date < start { return }
        finishing = nil
        if visible.progress < 0.1 {
            // The sleeve has barely entered. Keep moving from its current position.
            if next == from { self = Self(next) }
            return
        }
        from = leaving(visible.to)
        start = date
        if visible.progress < Self.strokeEnd {
            finishing = visible
            handoffDuration = min(Self.handoff, Self.duration * (Self.strokeEnd - visible.progress))
            start.addTimeInterval(handoffDuration)
        }
    }
}
