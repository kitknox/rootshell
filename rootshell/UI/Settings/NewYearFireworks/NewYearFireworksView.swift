//
//  NewYearFireworksView.swift
//  rootshell
//
//  Fireworks behind the Settings logo. Sits over a logo of
//  `FireworksStage.iconSide` points, cuts the logo out of what it draws so
//  the show reads as behind it, and overflows it on every side.
//

import SwiftUI

struct NewYearFireworksView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    /// The show starts with a rocket already climbing whenever Settings opens.
    @State private var start = Date()

    /// Room to leave above the logo for the high bursts.
    static let headroom: CGFloat = 72

    /// A held moment for Reduce Motion: the finale at its fullest.
    private static let stillTime = FireworksShow.finale + 8.1

    var body: some View {
        let painter = FireworksPainter(onLight: colorScheme == .light)
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion || !isVisible || scenePhase != .active)) { timeline in
            FireworksFrame(painter: painter, time: reduceMotion ? Self.stillTime : timeline.date.timeIntervalSince(start) + 0.35)
                .equatable()
        }
        .frame(width: FireworksStage.side, height: FireworksStage.side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            start = Date()
            isVisible = true
        }
        .onDisappear { isVisible = false }
    }
}

/// One instant of the show. Equatable, so the empty sky between shells costs nothing.
private struct FireworksFrame: View, Equatable {
    let painter: FireworksPainter
    let time: Double

    static func == (a: Self, b: Self) -> Bool {
        guard a.painter.onLight == b.painter.onLight else { return false }
        return a.time == b.time || (FireworksShow.shells(at: a.time).isEmpty && FireworksShow.shells(at: b.time).isEmpty)
    }

    var body: some View {
        Canvas { context, size in
            painter.draw(&context, size: size, time: time)
        }
    }
}
