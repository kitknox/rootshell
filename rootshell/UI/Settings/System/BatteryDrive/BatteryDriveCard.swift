//
//  BatteryDriveCard.swift
//  rootshell
//
//  The live road at the top of Settings → Battery. It redraws no faster than
//  the setting it illustrates allows, so the page keeps its own advice.
//

import SwiftUI
import UIKit

struct BatteryDriveCard: View {
    let scene: BatteryDriveMotion.Scene
    /// The redraw rate in force, for the readout and for the preview itself.
    let rate: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.self) private var environment
    @State private var isVisible = false
    @State private var width: CGFloat = 361
    @State private var motion: BatteryDriveMotion?
    /// The scenery, with the look it was painted for.
    @State private var scenery: (look: ScenicLook, art: Image)?

    private var height: CGFloat { min(max(width * 0.56, 190), 320) }
    /// Fine enough for paintwork; a phone's third pixel would cost more than it shows.
    private var renderScale: CGFloat { min(displayScale, 2) }

    var body: some View {
        let look = look
        ZStack {
            Color(look.sky.low.color())
            if let scenery, let motion {
                road(scenery.look, art: scenery.art, motion: motion)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.3) : nil, value: scene)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .overlay(alignment: .top) { readout(isDay: look.isDay) }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !reduceMotion else { return }
            motion?.flashHeadlights(at: Date.timeIntervalSinceReferenceDate)
        }
        .accessibilityHidden(true)
        .task(id: look) {
            // Lets the push start before the one frame this takes.
            if scenery == nil { try? await Task.sleep(for: .milliseconds(30)) }
            guard !Task.isCancelled, let art = BatteryDriveScenery.atlas(for: look) else { return }
            // The first visit after an install has to build the shader, so the road fades in once it can draw.
            try? await Self.shader(scale: displayScale, values: [], art: art).compile(as: .colorEffect)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { scenery = (look, art) }
        }
        .onAppear {
            isVisible = true
            if motion == nil { motion = BatteryDriveMotion(scene) }
        }
        .onDisappear { isVisible = false }
        .onChange(of: scene) { _, scene in motion?.select(scene) }
    }

    // MARK: Road

    @ViewBuilder
    private func road(_ look: ScenicLook, art: Image, motion: BatteryDriveMotion) -> some View {
        // A timeline mounted paused can stay blank on macOS 26, so a still is its own view.
        if isVisible, scenePhase == .active, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / Double(min(rate, 60)))) { timeline in
                picture(look, art: art, frame: motion.frame(at: timeline.date.timeIntervalSinceReferenceDate, aspect: width / height,
                                                            exposure: 0.5 / Double(min(rate, 60)), isStill: false))
            }
        } else if !reduceMotion, let latest = motion.latest {
            picture(look, art: art, frame: latest)
        } else {
            picture(look, art: art, frame: BatteryDriveMotion(scene).frame(at: 0, aspect: width / height, exposure: 0, isStill: true))
                .id(scene)
                .transition(.opacity)
        }
    }

    private func picture(_ look: ScenicLook, art: Image, frame: BatteryDriveFrame) -> some View {
        // Drawn small and enlarged, so each frame shades only the pixels `renderScale` asks for.
        let shrink = renderScale / displayScale
        let size = CGSize(width: width * shrink, height: height * shrink)
        let values = frame.uniforms(size: size, look: look)
        return Rectangle()
            .fill(.black)
            .colorEffect(Self.shader(scale: displayScale, values: values, art: art))
            .frame(width: size.width, height: size.height)
            .drawingGroup(opaque: true)
            .scaleEffect(1 / shrink)
            .frame(width: width, height: height)
    }

    private static func shader(scale: CGFloat, values: [Float], art: Image) -> Shader {
        ShaderLibrary.batteryDrive(.float(scale), .floatArray(values), .image(art))
    }

    // MARK: Readout

    private func readout(isDay: Bool) -> some View {
        HStack {
            chip {
                Image(systemName: "gauge.with.dots.needle.67percent")
                Text("\(rate) Hz", comment: "Battery settings preview: refresh rate readout, e.g. 60 Hz")
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(rate)))
            }
            Spacer(minLength: 8)
            chip {
                Image(systemName: scene.isPlugged ? "bolt.fill" : "battery.75percent")
                    .foregroundStyle(scene.isPlugged ? AnyShapeStyle(.yellow) : AnyShapeStyle(.primary))
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .padding(10)
        .environment(\.colorScheme, isDay ? .light : .dark)
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: rate)
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: scene.isPlugged)
    }

    /// Matches the theme room's name chip.
    private func chip(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 6, content: content)
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
    }

    // MARK: Look

    private var look: ScenicLook {
        let accent = PreviewRGB((sheetThemeColors?.accentColor ?? Color.accentColor).resolve(in: environment))
        let home = ThemeRoomState.current
        return ScenicLook(palette: home.palette, accent: accent, room: home.room)
    }
}
