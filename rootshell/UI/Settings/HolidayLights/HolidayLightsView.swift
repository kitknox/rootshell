//
//  HolidayLightsView.swift
//  rootshell
//
//  The lights over the Settings logo. Lays itself out around a logo of
//  `HolidayLightString.iconSide` points and overflows it on every side.
//

import SwiftUI

struct HolidayLightsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashingLights
    @Environment(\.scenePhase) private var scenePhase
    // Built on appear and dropped with the view: nothing outlives Settings.
    @State private var painter: HolidayLightsPainter?
    @State private var isVisible = false

    private var steady: Bool { reduceMotion || dimFlashingLights }

    /// Room to leave above and below the logo so bulbs clear its neighbors.
    static let overhang: CGFloat = 32

    var body: some View {
        ZStack {
            if let painter {
                // Stops ticking when scrolled away, covered by a pushed screen, or backgrounded.
                let interval = PowerManager.shared.effectIntervalScale / 30
                TimelineView(.animation(minimumInterval: interval, paused: steady || !isVisible || scenePhase != .active)) { timeline in
                    HolidayLightsFrame(painter: painter, levels: levels(at: timeline.date, bulbs: painter.string.bulbs))
                        .equatable()
                }
            }
        }
        .frame(width: HolidayLightString.side, height: HolidayLightString.side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { rebuild() }
        // Lists can prefetch this row well before it scrolls into view.
        .onScrollVisibilityChange(threshold: 0.35) { isVisible = $0 }
        .onDisappear { isVisible = false }
        .onChange(of: colorScheme) { _, _ in rebuild() }
    }

    private func rebuild() {
        let onLight = colorScheme == .light
        guard painter?.onLight != onLight else { return }
        painter = HolidayLightsPainter(string: painter?.string ?? .make(), onLight: onLight)
    }

    /// Stepped to 8 bits, so a program that is holding still stops redrawing.
    private func levels(at date: Date, bulbs: [HolidayBulb]) -> [UInt8] {
        // Reopening Settings joins the same show, even after the view was discarded.
        let levels = steady
            ? HolidayLightsShow.steadyLevels(count: bulbs.count)
            : HolidayLightsShow.levels(at: date.timeIntervalSinceReferenceDate, bulbs: bulbs)
        return levels.map { UInt8(($0 * 255).rounded()) }
    }
}

/// The pool beneath each lamp and the physical string above the pools are
/// independent of brightness. Keep their canvases out of frame updates.
private struct HolidayLightsStaticLayer: View, Equatable {
    enum Surface: Equatable {
        case pool(Int), strand, glass
    }

    let painter: HolidayLightsPainter
    let surface: Surface

    static func == (a: Self, b: Self) -> Bool {
        a.surface == b.surface && a.painter.onLight == b.painter.onLight && a.painter.string == b.painter.string
    }

    var body: some View {
        Canvas { context, size in
            switch surface {
            case .pool(let index): painter.drawPool(&context, index: index)
            case .strand: painter.drawStatic(&context, size: size)
            case .glass: painter.drawReflections(&context, size: size)
            }
        }
    }
}

/// The light itself. Equatable on its levels, so identical frames cost nothing.
private struct HolidayLightsFrame: View, Equatable {
    let painter: HolidayLightsPainter
    let levels: [UInt8]

    static func == (a: Self, b: Self) -> Bool {
        a.levels == b.levels && a.painter.onLight == b.painter.onLight && a.painter.string == b.painter.string
    }

    var body: some View {
        // Filaments are far brighter near full than a linear ramp shows.
        let glow = levels.map { pow(Double($0) / 255, 1.4) }
        let diameter = HolidayLightsPainter.poolRadius * 2
        ZStack {
            ForEach(painter.frames.indices, id: \.self) { index in
                HolidayLightsStaticLayer(painter: painter, surface: .pool(index))
                    .equatable()
                    .frame(width: diameter, height: diameter)
                    .opacity(glow[index])
                    .position(painter.frames[index].center)
            }
            HolidayLightsStaticLayer(painter: painter, surface: .strand)
                .equatable()
            Canvas { context, size in
                painter.drawLit(&context, size: size, glow: glow)
            }
            HolidayLightsStaticLayer(painter: painter, surface: .glass)
                .equatable()
        }
    }
}
