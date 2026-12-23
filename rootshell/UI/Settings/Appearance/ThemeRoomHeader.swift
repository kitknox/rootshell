//
//  ThemeRoomHeader.swift
//  rootshell
//
//  The room card at the top of Settings → Theme and the theme picker. It
//  collapses into a slim band as the theme list scrolls, and repaints itself
//  when the theme changes.
//

import SwiftUI

struct ThemeRoomHeader: View {
    let theme: ThemeManager.ThemeInfo?
    let fold: ThemeRoomFold
    let expandedHeight: CGFloat
    let collapsedHeight: CGFloat
    /// Sun or moon when picking a Day or Night theme.
    let slotSymbol: String?
    let onLocate: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var cardWidth: CGFloat = 0
    @State private var transition: ThemeRoomTransition?
    @State private var touch: (location: CGPoint, date: Date)?

    private var collapse: Double { fold.shownCollapse }
    private var isPeeking: Bool { fold.isPeeking }

    private var height: CGFloat { expandedHeight + (collapsedHeight - expandedHeight) * collapse }
    private var radius: CGFloat { 18 - 4 * collapse }

    var body: some View {
        // The first layout can precede the initial onChange on Catalyst.
        // Draw the supplied theme even before we have transition history.
        ZStack(alignment: .top) {
            if let transition = transition ?? theme.map({ ThemeRoomTransition(ThemeRoomState($0)) }) {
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
                fold.setPeek(!isPeeking, reduceMotion: reduceMotion)
            } else if !reduceMotion {
                touch = (location, .now)
            }
        }
        // Pinching opens or closes the room in place.
        .simultaneousGesture(MagnifyGesture().onEnded { value in
            if value.magnification > 1.1 {
                fold.setPeek(true, reduceMotion: reduceMotion)
            } else if value.magnification < 0.9 {
                fold.setPeek(false, reduceMotion: reduceMotion)
            }
        })
        .overlay(alignment: .topLeading) { if theme != nil { nameChip } }
        .overlay(alignment: .topTrailing) {
            if isPeeking || collapse > 0.05 {
                Button { fold.setPeek(!isPeeking, reduceMotion: reduceMotion) } label: {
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
        .onChange(of: theme.map(ObjectIdentifier.init), initial: true) { _, _ in
            guard transition != nil else { return repaint() }
            // The page retints itself first. Starting after that keeps the roller from skipping its first frames.
            Task { repaint() }
        }
        .onChange(of: reduceMotion) { _, _ in repaint() }
        .task { await RetrieverPortrait.prepare() }
    }

    private var roomScheme: ColorScheme {
        (transition?.target.palette.isLight ?? theme?.isLight ?? false) ? .light : .dark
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
        let next = ThemeRoomState(theme).painted()
        if reduceMotion || transition == nil {
            transition = ThemeRoomTransition(next)
        } else {
            let now = Date.now
            transition?.select(next, at: now) { room in
                guard cardWidth > 1 else { return room }
                return room.held(size: CGSize(width: cardWidth, height: expandedHeight), scale: displayScale, time: ThemeRoomPicture.clock(now))
            }
        }
    }
}

extension ThemeRoomState {
    init(_ theme: ThemeManager.ThemeInfo) {
        let colors = theme.colors
        let palette = ThemeRoomPalette(background: colors.background, foreground: colors.foreground,
                                       cursor: colors.cursor, palette: colors.palette)
        self.init(palette: palette, room: ThemeRoom(name: theme.name, isLight: palette.isLight))
    }

    /// The room of the theme in use, or a plain one in the palette's own fallback colors.
    @MainActor
    static var current: ThemeRoomState {
        if let theme = ThemeManager.shared.currentThemeInfo { return ThemeRoomState(theme) }
        let palette = ThemeRoomPalette(background: "", foreground: "", cursor: "", palette: [])
        return ThemeRoomState(palette: palette, room: ThemeRoom(name: "", isLight: palette.isLight))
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
    @State private var isRepainting = false

    var body: some View {
        ZStack {
            // Keep a real frame on screen while the animation clock is stopped.
            // On macOS 26 a timeline mounted paused can stay blank until a resize.
            if isVisible && scenePhase == .active && !reduceMotion {
                // The roller crosses fast enough to need every frame; the room at rest doesn't.
                TimelineView(.animation(minimumInterval: isRepainting ? 1.0 / 60.0 : 1.0 / 30.0)) { timeline in
                    canvas(at: timeline.date)
                        .onChange(of: transition.frame(at: timeline.date).progress < 1) { _, painting in isRepainting = painting }
                }
            } else {
                canvas(at: .now)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func canvas(at date: Date) -> some View {
        let frame = transition.frame(at: date)
        let pulse = touch.flatMap { touch -> ThemeRoomPulse? in
            let age = date.timeIntervalSince(touch.date)
            return age < 1.4 ? ThemeRoomPulse(location: touch.location, age: max(0, age)) : nil
        }
        return GeometryReader { proxy in
            if proxy.size.width > 1, proxy.size.height > 1 {
                ThemeRoomPicture(size: CGSize(width: proxy.size.width, height: expandedHeight), band: proxy.size.height, from: frame.from, to: frame.to,
                                 progress: frame.progress, time: ThemeRoomPicture.clock(date),
                                 reduceMotion: reduceMotion, pulse: pulse)
            }
        }
    }
}

/// Scroll-driven collapse and in-place peek for a room floating over a theme list.
@Observable
final class ThemeRoomFold {
    /// 0 with the room fully shown, 1 once it has shrunk to the band.
    private(set) var collapse = 0.0
    /// The room opened in place over the list, wherever it is scrolled to.
    private(set) var isPeeking = false
    @ObservationIgnored private var offset: CGFloat = 0
    @ObservationIgnored private var peekOffset: CGFloat = 0
    /// A room opened for a theme change ignores scrolling until its repaint is done.
    @ObservationIgnored private var holdUntil = Date.distantPast

    /// A peeking room is drawn fully open.
    var shownCollapse: Double { isPeeking ? 0 : collapse }

    /// `range` is how far the list scrolls while the room shrinks to the band.
    func scrolled(to offset: CGFloat, range: CGFloat, reduceMotion: Bool) {
        self.offset = offset
        if range > 0 {
            let next = min(max(offset / range, 0), 1)
            if next != collapse { collapse = next }
        }
        // Scrolling on puts an opened room back to the band, once a repaint
        // that opened it has had time to play.
        if isPeeking, Date() > holdUntil, abs(offset - peekOffset) > 40 {
            setPeek(false, reduceMotion: reduceMotion)
        }
    }

    /// Opens the room over the list without scrolling; only while it is shrunk.
    func setPeek(_ open: Bool, reduceMotion: Bool) {
        guard open != isPeeking, !open || collapse > 0.05 else { return }
        peekOffset = offset
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { isPeeking = open }
    }

    /// Picking a theme with the room shrunk opens it for the repaint. It stays
    /// open until a scroll or tap; closing on a timer moved the list under a
    /// finger reaching for the room.
    func themeChanged(reduceMotion: Bool) {
        guard !reduceMotion, collapse > 0.05 else { return }
        holdUntil = Date().addingTimeInterval(ThemeRoomTransition.duration + ThemeRoomTransition.handoff)
        setPeek(true, reduceMotion: false)
    }
}

extension View {
    /// Reserves `inset` above the list's rows for the floating room, and folds
    /// the room as the list scrolls through `range`.
    func themeRoomScrolling(_ fold: ThemeRoomFold, inset: CGFloat, range: CGFloat) -> some View {
        modifier(ThemeRoomScrolling(fold: fold, inset: inset, range: range))
    }
}

private struct ThemeRoomScrolling: ViewModifier {
    let fold: ThemeRoomFold
    let inset: CGFloat
    let range: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentMargins(.top, inset, for: .scrollContent)
            .contentMargins(.top, inset, for: .scrollIndicators)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                fold.scrolled(to: offset, range: range, reduceMotion: reduceMotion)
            }
    }
}
