//
//  ThemeRoomHeader.swift
//  rootshell
//
//  The room card at the top of Settings → Theme. It collapses into a slim
//  band as the theme list scrolls, and repaints itself when the theme changes.
//

import SwiftUI

struct ThemeRoomHeader: View {
    let theme: ThemeManager.ThemeInfo?
    /// 0 is the full room, 1 the slim band.
    let collapse: Double
    let isPeeking: Bool
    let expandedHeight: CGFloat
    let collapsedHeight: CGFloat
    /// Sun or moon when picking a Day or Night theme.
    let slotSymbol: String?
    let onLocate: () -> Void
    /// Tapping or pinching the room opens or closes it in place.
    let onTap: () -> Void
    let onPinch: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cardWidth: CGFloat = 0
    @State private var transition: ThemeRoomTransition?
    @State private var touch: (location: CGPoint, date: Date)?

    private var height: CGFloat { expandedHeight + (collapsedHeight - expandedHeight) * collapse }
    private var radius: CGFloat { 18 - 4 * collapse }

    var body: some View {
        ZStack(alignment: .top) {
            if let transition {
                ThemeRoomCanvas(transition: transition, touch: touch, reduceMotion: reduceMotion,
                                expandedHeight: expandedHeight)
                    .frame(height: height)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = $0 }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { location in
            if isPeeking || collapse > 0.05 {
                onTap()
            } else if !reduceMotion {
                touch = (location, .now)
            }
        }
        .simultaneousGesture(MagnifyGesture().onEnded { onPinch($0.magnification) })
        .overlay(alignment: .topLeading) { if theme != nil { nameChip } }
        .overlay(alignment: .topTrailing) {
            if isPeeking || collapse > 0.05 {
                Button(action: onTap) {
                    Image(systemName: isPeeking ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                        .frame(width: 28, height: 28)
                        .background(.regularMaterial, in: Circle())
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .environment(\.colorScheme, roomScheme)
                .accessibilityLabel(Text("Show or Hide Room"))
            }
        }
        .accessibilityElement(children: .contain)
        // Custom theme edits can replace the colors while keeping the same name.
        .onChange(of: theme.map(ObjectIdentifier.init), initial: true) { _, _ in repaint() }
        .onChange(of: reduceMotion) { _, _ in repaint() }
    }

    private var roomScheme: ColorScheme {
        (transition?.target.palette.isLight ?? false) ? .light : .dark
    }

    private var nameChip: some View {
        Button(action: onLocate) {
            HStack(spacing: 6) {
                if let slotSymbol {
                    Image(systemName: slotSymbol)
                        .foregroundStyle(slotSymbol.hasPrefix("sun") ? Color.orange : Color.indigo)
                }
                // Keep the family and the variant visible on narrow cards.
                Text(theme?.displayName ?? "")
                    .lineLimit(1)
                    .allowsTightening(true)
                    .truncationMode(.middle)
                    .contentTransition(.opacity)
                Image(systemName: "scope")
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10)
            .frame(minHeight: 28, maxHeight: 40)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: max(0, min(cardWidth - 48, max(184, cardWidth * 0.7))), alignment: .leading)
        .accessibilityLabel(Text("Show Current Theme in List"))
        .accessibilityValue(Text(theme?.displayName ?? ""))
        .environment(\.colorScheme, roomScheme)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: theme?.id)
    }

    private func repaint() {
        touch = nil
        guard let theme else {
            transition = nil
            return
        }
        let next = Self.state(theme)
        if reduceMotion || transition == nil {
            transition = ThemeRoomTransition(next)
        } else {
            transition?.select(next, at: .now)
        }
    }

    private static func state(_ theme: ThemeManager.ThemeInfo) -> ThemeRoomState {
        let colors = theme.colors
        let palette = ThemeRoomPalette(background: colors.background, foreground: colors.foreground,
                                       cursor: colors.cursor, palette: colors.palette)
        return ThemeRoomState(palette: palette, room: ThemeRoom(name: theme.name, isLight: palette.isLight))
    }
}

/// One clock drives both the stroke and the room's ambient life.
private struct ThemeRoomCanvas: View {
    let transition: ThemeRoomTransition
    let touch: (location: CGPoint, date: Date)?
    let reduceMotion: Bool
    let expandedHeight: CGFloat

    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || !isVisible || scenePhase != .active)) { timeline in
            let frame = transition.frame(at: timeline.date)
            let time = timeline.date.timeIntervalSinceReferenceDate
            let pulse = touch.flatMap { touch -> ThemeRoomPulse? in
                let age = timeline.date.timeIntervalSince(touch.date)
                return age < 1.4 ? ThemeRoomPulse(location: touch.location, age: max(0, age)) : nil
            }
            Canvas { context, size in
                let roomSize = CGSize(width: size.width, height: expandedHeight)
                ThemeRoomScene.draw(&context, size: roomSize, from: frame.from, to: frame.to, progress: frame.progress,
                                    time: time, reduceMotion: reduceMotion, pulse: pulse, band: size.height)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }
}
