//
//  HolidayLightsView.swift
//  rootshell
//
//  The lights over the Settings logo. Lays itself out around a logo of
//  `HolidayLightString.logoSide` points and overflows it on every side.
//

import SwiftUI

struct HolidayLightsView: View {
    /// The logo's artwork, which the lamps light.
    let logo: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashingLights
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var isVisible = false

    /// Room to leave above and below the logo so lamps clear its neighbors.
    static let overhang: CGFloat = 34

    var body: some View {
        // Stops when scrolled away, covered by a pushed screen, or backgrounded.
        let saving = PowerManager.shared.effectIntervalScale
        let steady = reduceMotion || dimFlashingLights
        HolidayLightsSurface(
            logo: logo,
            row: sheetThemeColors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground),
            onLight: colorScheme == .light,
            playback: .init(running: isVisible && scenePhase == .active, steady: steady,
                            framesPerSecond: Float(30 / saving), extendedRange: saving == 1 && !steady)
        )
        .frame(width: HolidayLightString.side, height: HolidayLightString.side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // Lists can prefetch this row well before it scrolls into view.
        .onScrollVisibilityChange(threshold: 0.35) { isVisible = $0 }
        .onDisappear { isVisible = false }
    }
}
