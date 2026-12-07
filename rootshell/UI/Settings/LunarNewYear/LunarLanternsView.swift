//
//  LunarLanternsView.swift
//  rootshell
//
//  Lanterns around the Settings logo for Lunar New Year. Sits over a logo
//  of `LanternStage.iconSide` points, cuts the logo out of what lies
//  behind it, and overflows it on every side.
//

import SwiftUI

struct LunarLanternsView: View {
    let occasion: LunarNewYearSeason.Occasion

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    // Built on appear and dropped with the view: nothing outlives Settings.
    @State private var painter: LunarLanternsPainter?
    @State private var isVisible = false
    /// The moon rises and the sky lanterns set off whenever Settings opens.
    @State private var start = Date()

    /// Room to leave above the logo for the line and the moon.
    static let headroom: CGFloat = 60

    /// Reduce Motion holds the scene once the moon is up and the sky is busy.
    private static let stillTime = 24.0

    var body: some View {
        ZStack {
            if let painter {
                // Lanterns sway and flicker slowly, so 30 frames a second is plenty.
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || !isVisible || scenePhase != .active)) { timeline in
                    let time = reduceMotion ? Self.stillTime : timeline.date.timeIntervalSince(start)
                    Canvas { context, size in
                        painter.draw(&context, size: size, time: time)
                    }
                }
            }
        }
        .frame(width: LanternStage.side, height: LanternStage.side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            start = Date()
            rebuild()
            isVisible = true
        }
        .onDisappear { isVisible = false }
        .onChange(of: colorScheme) { _, _ in rebuild() }
    }

    private func rebuild() {
        let onLight = colorScheme == .light
        guard painter?.onLight != onLight || painter?.occasion != occasion else { return }
        painter = LunarLanternsPainter(occasion: occasion, onLight: onLight)
    }
}
