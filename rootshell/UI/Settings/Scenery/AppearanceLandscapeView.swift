//
//  AppearanceLandscapeView.swift
//  rootshell
//
//  The Appearance picker's landscape. Changing the mode turns the sky's wheel
//  from one end to the other, so there is a sunset between day and night.
//

import SwiftUI

struct AppearanceLandscapeView: View {
    let isNight: Bool
    /// The system picks the time of day: shows the track the sun and moon keep to.
    let followsSystem: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var land: Image?

    /// Whoever lives in the theme's room, if they would be happy outdoors; otherwise the dog.
    private var resident: ThemeRoomState {
        let home = ThemeRoomState.current
        var room = home.room
        if ![.cat, .fox, .owl].contains(room.companion) { room.companion = .dog }
        return ThemeRoomState(palette: home.palette, room: room)
    }

    var body: some View {
        let resident = resident
        ZStack {
            Color(isNight ? Color(red: 0.08, green: 0.11, blue: 0.27) : Color(red: 0.52, green: 0.75, blue: 0.97))
            if let land {
                Turning(night: isNight ? 1 : 0, follow: followsSystem ? 1 : 0, land: land, reduceMotion: reduceMotion)
                    // Reduce Motion fades from one still to the other, with no journey across the sky.
                    .id(reduceMotion && isNight)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.4) : .easeInOut(duration: 1.8), value: isNight)
        .animation(.easeInOut(duration: 0.5), value: followsSystem)
        .task(id: resident) {
            // Lets a push start before the one frame this takes.
            if land == nil { try? await Task.sleep(for: .milliseconds(30)) }
            guard !Task.isCancelled, let art = AppearanceLandscapeArt.atlas(resident: resident) else { return }
            withAnimation(.easeOut(duration: 0.3)) { land = art }
        }
    }
}

/// SwiftUI interpolates `night`, so a change of mind mid-sunset turns back from wherever the sun is.
private struct Turning: View, Animatable {
    var night: Double
    var follow: Double
    let land: Image
    let reduceMotion: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var isVisible = false

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(night, follow) }
        set { night = newValue.first; follow = newValue.second }
    }

    var body: some View {
        // A timeline mounted paused can stay blank on macOS 26, so a still is its own view.
        ZStack {
            if isVisible, scenePhase == .active, !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    picture(at: timeline.date)
                }
            } else {
                picture(at: .now)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func picture(at date: Date) -> some View {
        let time = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
        let night = night, follow = follow, land = land
        let scale = displayScale, still = reduceMotion ? 1.0 : 0
        return Rectangle()
            .fill(.black)
            .visualEffect { content, proxy in
                content.colorEffect(ShaderLibrary.appearanceLandscape(
                    .float2(proxy.size), .float(scale), .float(night), .float(follow), .float(time), .float(still), .image(land)))
            }
    }
}
