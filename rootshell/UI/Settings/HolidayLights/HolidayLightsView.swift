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
    @Environment(\.scenePhase) private var scenePhase
    // Built on appear and dropped with the view: nothing outlives Settings.
    @State private var painter: HolidayLightsPainter?
    @State private var isVisible = false

    /// Room to leave above and below the logo so bulbs clear its neighbors.
    static let overhang: CGFloat = 24

    var body: some View {
        ZStack {
            if let painter {
                HolidayLightsStringLayer(painter: painter)
                    .equatable()
                // Stops ticking when scrolled away, covered by a pushed screen, or backgrounded.
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || !isVisible || scenePhase != .active)) { timeline in
                    HolidayLightsGlowLayer(painter: painter, levels: levels(at: timeline.date, bulbs: painter.string.bulbs))
                        .equatable()
                }
            }
        }
        .frame(width: HolidayLightString.side, height: HolidayLightString.side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            rebuild()
            isVisible = true
        }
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
        let levels = reduceMotion
            ? HolidayLightsShow.steadyLevels(count: bulbs.count)
            : HolidayLightsShow.levels(at: date.timeIntervalSinceReferenceDate, bulbs: bulbs)
        return levels.map { UInt8(($0 * 255).rounded()) }
    }
}

/// Wire, sockets and unlit glass. Equatable so the timeline never redraws it.
private struct HolidayLightsStringLayer: View, Equatable {
    let painter: HolidayLightsPainter

    static func == (a: Self, b: Self) -> Bool {
        a.painter.onLight == b.painter.onLight && a.painter.string == b.painter.string
    }

    var body: some View {
        Canvas { context, size in
            painter.drawStatic(&context, size: size)
        }
    }
}

/// The light itself. Equatable on its levels, so identical frames cost nothing.
private struct HolidayLightsGlowLayer: View, Equatable {
    let painter: HolidayLightsPainter
    let levels: [UInt8]

    static func == (a: Self, b: Self) -> Bool {
        a.levels == b.levels && a.painter.onLight == b.painter.onLight
    }

    var body: some View {
        Canvas { context, size in
            painter.drawLit(&context, size: size, levels: levels.map { Double($0) / 255 })
        }
    }
}
