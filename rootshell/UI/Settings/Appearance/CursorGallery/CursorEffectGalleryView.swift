//
//  CursorEffectGalleryView.swift
//  rootshell
//
//  Settings → Cursor → Cursor Effect: a stage playing the chosen effect in a
//  vim session, over a gallery of every effect running live in the theme.
//

import SwiftUI

// MARK: - Gallery

struct CursorEffectGalleryView: View {
    @Bindable private var cursorManager = CursorManager.shared
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = CursorStageClock()
    @State private var slowMotion = false

    private var look: CursorStageLook {
        CursorStageLook(theme: sheetThemeColors?.terminal ?? ThemeManager.shared.currentThemeInfo?.colors ?? .default,
                        cursor: cursorManager)
    }

    private var pageBackground: Color {
        sheetThemeColors?.background ?? Color(uiColor: .systemGroupedBackground)
    }

    var body: some View {
        let look = look
        Group {
            if verticalSizeClass == .compact {
                HStack(alignment: .top, spacing: 0) {
                    stageBlock(look: look, height: nil)
                        .frame(maxWidth: 420)
                    gallery(look: look)
                }
            } else {
                VStack(spacing: 0) {
                    stageBlock(look: look, height: horizontalSizeClass == .regular ? 250 : 206)
                    gallery(look: look)
                }
            }
        }
        .background(pageBackground.ignoresSafeArea())
        .navigationTitle("Cursor Effect")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: cursorManager.cursorEffect)
    }

    private func stageBlock(look: CursorStageLook, height: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CursorEffectStageCard(effect: cursorManager.cursorEffect, look: look, clock: clock)
                .frame(height: height)
                .frame(maxHeight: height == nil ? .infinity : nil)
            CursorEffectCaption(effect: cursorManager.cursorEffect, slowMotion: slowMotion, reduceMotion: reduceMotion) {
                slowMotion.toggle()
                clock.setSpeed(slowMotion ? 0.25 : 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func gallery(look: CursorStageLook) -> some View {
        ScrollView {
            CursorEffectGalleryGrid(look: look, clock: clock, selection: cursorManager.cursorEffect, select: select)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
    }

    private func select(_ effect: CursorEffect) {
        guard effect != cursorManager.cursorEffect,
              !SettingFileLock.isReadOnly(Settings.Cursor.effect.name) else { return }
        withAnimation(.smooth(duration: 0.3)) { cursorManager.cursorEffect = effect }
    }

}

/// The None tile, then each family's tiles under its heading.
struct CursorEffectGalleryGrid: View {
    let look: CursorStageLook
    let clock: CursorStageClock
    let selection: CursorEffect
    let select: (CursorEffect) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            CursorEffectNoneTile(look: look, clock: clock, isSelected: selection == .none) { select(.none) }
            ForEach(CursorEffectFamily.allCases) { family in
                familySection(family)
            }
            Text("Previews follow your theme and cursor settings. Effects draw only while the cursor moves.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        }
    }

    private func familySection(_ family: CursorEffectFamily) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Label {
                    Text(family.title)
                } icon: {
                    if family == .spectrum {
                        Image(systemName: family.symbol).symbolRenderingMode(.multicolor)
                    } else {
                        Image(systemName: family.symbol)
                            .foregroundStyle(family.tint(look: look).color())
                    }
                }
                .font(.headline)
                Text(family.caption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 280), spacing: 12)], spacing: 12) {
                ForEach(family.effects, id: \.self) { effect in
                    CursorEffectTile(effect: effect, look: look, clock: clock, offset: Self.stagger(effect),
                                     isSelected: selection == effect) { select(effect) }
                }
            }
        }
    }

    /// Tiles move a beat apart, so a wave of trails runs down the grid.
    private static func stagger(_ effect: CursorEffect) -> Double {
        Double(effect.shaderIndex) * 0.37
    }
}

private extension CursorEffectFamily {
    func tint(look: CursorStageLook) -> PreviewRGB {
        effects.first?.swatches(cursor: look.cursor, aurora: look.aurora).first ?? look.cursor
    }
}

// MARK: - Stage card

/// The editor stage: a terminal panel lit by its effect. Tapping it sends the
/// cursor to the tapped cell, and the script resumes from there.
struct CursorEffectStageCard: View {
    let effect: CursorEffect
    let look: CursorStageLook
    let clock: CursorStageClock

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path = CursorStagePath(script: .editor(style: "block", effect: "none"))
    @State private var size: CGSize = .zero
    @State private var taps = 0

    private static let panelInset: CGFloat = 12
    private static let textInset: CGFloat = 8

    /// The cursor line stays out of full-screen programs, so it plays at a prompt.
    private var script: CursorStageScript {
        look.line
            ? .prompt(style: look.style.rawValue, effect: effect.rawValue)
            : .editor(style: look.style.rawValue, effect: effect.rawValue)
    }

    var body: some View {
        CursorStagePlayer(path: path, clock: clock, effect: effect, still: still) { time, frame in
            let panel = CGSize(width: max(size.width - Self.panelInset * 2, 1),
                               height: max(size.height - Self.panelInset * 2, 1))
            ZStack {
                CursorStageAmbience(effect: effect, look: look, time: time, frame: frame, panel: panel,
                                    inset: Self.panelInset, textInset: Self.textInset, script: path.script)
                CursorStageTerminal(script: path.script, look: look, effect: effect, frame: frame, time: time,
                                    size: panel, inset: Self.textInset)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(CursorStageAmbience.rim(effect: effect, look: look, time: time, frame: frame), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(look.isLight ? 0.12 : 0.35), radius: 10, y: 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { location in tap(at: location) }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: taps)
        .accessibilityElement()
        .accessibilityLabel(Text("Cursor Effect Preview"))
        .accessibilityValue(Text(effect.displayName))
        .onAppear { path.script = script }
        .onChange(of: look.style) { _, _ in path.script = script }
        .onChange(of: look.line) { _, _ in replay() }
        .onChange(of: effect) { _, _ in replay() }
    }

    /// Reduce Motion holds a frame partway through the `gg` jump.
    private var still: Double? {
        guard reduceMotion else { return nil }
        let jump = path.script.steps.first { $0.keys == "gg" }?.at ?? path.script.steps.last?.at ?? 0
        return path.start + jump + max(effect.trailDuration, 0.2) * 0.35
    }

    /// A new effect plays at once, jumping from wherever the cursor is.
    private func replay() {
        path.script = script
        guard !reduceMotion else { return }
        let now = clock.time(at: .now)
        let current = path.frame(at: now).cell
        path.detour = nil
        path.lead = current
        path.start = now
    }

    private func tap(at location: CGPoint) {
        guard !reduceMotion else { return }
        let panel = CGSize(width: size.width - Self.panelInset * 2, height: size.height - Self.panelInset * 2)
        let layout = CursorStageLayout(size: panel, script: path.script, inset: Self.textInset)
        let point = CGPoint(x: location.x - Self.panelInset, y: location.y - Self.panelInset)
        let target = layout.cell(at: point, script: path.script)
        let now = clock.time(at: .now)
        let current = path.frame(at: now)
        guard target != current.cell else { return }
        path.detour = .init(from: current.cell, to: target, at: now, typed: current.typed)
        path.lead = target
        path.start = now + CursorStagePath.detourHold * clock.speed
        taps += 1
    }
}

/// The stage behind the panel: a theme-tinted backdrop, and the effect's light
/// gathering around the cursor while it moves.
struct CursorStageAmbience: View {
    let effect: CursorEffect
    let look: CursorStageLook
    let time: Double
    let frame: CursorStageFrame
    let panel: CGSize
    let inset: CGFloat
    let textInset: CGFloat
    let script: CursorStageScript

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let light = look.isLight
            let glow = Self.glowColor(effect: effect, look: look, time: time)
            // The backdrop carries a trace of the effect's color even at rest.
            let top = look.background.mix(glow, light ? 0.08 : 0.13).mix(.black, light ? 0.03 : 0.14)
            let bottom = look.background.mix(glow, light ? 0.04 : 0.06).mix(.black, light ? 0.1 : 0.42)
            context.fill(Path(rect), with: .linearGradient(Gradient(colors: [top.color(), bottom.color()]),
                                                          startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))

            let activity = Self.activity(effect: effect, time: time, frame: frame)
            let layout = CursorStageLayout(size: panel, script: script, inset: textInset)
            let cell = layout.rect(frame.cell).offsetBy(dx: inset, dy: inset)
            let center = CGPoint(x: cell.midX, y: cell.midY)
            let radius = max(size.width, size.height) * (0.45 + 0.2 * activity)
            let strength = (light ? 0.10 : 0.16) + (light ? 0.22 : 0.42) * activity
            context.fill(Path(rect), with: .radialGradient(
                Gradient(colors: [glow.color(strength), glow.color(strength * 0.35), .clear]),
                center: center, startRadius: 0, endRadius: radius
            ))
        }
    }

    /// 1 as a move lands, easing to 0 as its trail finishes.
    static func activity(effect: CursorEffect, time: Double, frame: CursorStageFrame) -> Double {
        guard effect != .none, frame.cell != frame.previous else { return 0 }
        let span = max(effect.trailDuration, 0.25) * 1.8
        let t = min(max((time - frame.change) / span, 0), 1)
        return (1 - t) * (1 - t)
    }

    /// The panel's edge catching the light.
    static func rim(effect: CursorEffect, look: CursorStageLook, time: Double, frame: CursorStageFrame) -> Color {
        let light = activity(effect: effect, time: time, frame: frame)
        return glowColor(effect: effect, look: look, time: time).color(0.1 + 0.5 * light)
    }

    /// Multicolored effects cycle their light through their swatches.
    static func glowColor(effect: CursorEffect, look: CursorStageLook, time: Double) -> PreviewRGB {
        let chips = effect.swatches(cursor: look.cursor, aurora: look.aurora)
        guard chips.count > 1 else { return chips.first ?? look.cursor }
        // Staggered Reduce Motion stills sit at negative times; floor keeps the index in range.
        let position = (time * 0.35 - floor(time * 0.35)) * Double(chips.count)
        let index = Int(position) % chips.count
        let blend = position - floor(position)
        return chips[index].mix(chips[(index + 1) % chips.count], PreviewKit.ease(blend))
    }
}

// MARK: - Caption

/// The effect's name and description beside the slow-motion switch.
private struct CursorEffectCaption: View {
    let effect: CursorEffect
    let slowMotion: Bool
    let reduceMotion: Bool
    let toggleSlowMotion: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(effect.displayName)
                    .font(.title3.weight(.semibold))
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: effect)
                // Every description laid out at once so the block keeps its height.
                ZStack(alignment: .topLeading) {
                    ForEach(CursorEffect.allCases, id: \.self) { candidate in
                        Text(candidate.description)
                            .opacity(candidate == effect ? 1 : 0)
                            .accessibilityHidden(candidate != effect)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .animation(.easeInOut(duration: 0.25), value: effect)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !reduceMotion {
                Button(action: toggleSlowMotion) {
                    Image(systemName: "tortoise.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .symbolEffect(.bounce, value: slowMotion)
                        .foregroundStyle(slowMotion ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                        .frame(width: 38, height: 38)
                        .background {
                            Circle().fill(slowMotion ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.08)))
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(Text("Slow Motion"))
                .accessibilityAddTraits(slowMotion ? .isSelected : [])
                .animation(.smooth(duration: 0.25), value: slowMotion)
            }
        }
    }
}

// MARK: - Tiles

/// Shrinks under a finger, like a card being pressed.
struct CursorTilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.35), value: configuration.isPressed)
    }
}

/// A shell session playing one effect, labeled with its name and colors.
private struct CursorEffectTile: View {
    let effect: CursorEffect
    let look: CursorStageLook
    let clock: CursorStageClock
    let offset: Double
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                CursorEffectThumbnail(effect: effect, look: look, clock: clock, offset: offset)
                    .aspectRatio(1.6, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            CursorEffectCheck()
                                .padding(6)
                                .transition(.scale(scale: 0.4).combined(with: .opacity))
                        }
                    }
                    .padding([.horizontal, .top], 6)

                HStack(spacing: 6) {
                    Text(effect.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    CursorEffectSwatches(effect: effect, look: look)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
            }
            .background(CursorTileChrome.fill(sheetThemeColors), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { CursorTileChrome.border(isSelected: isSelected) }
            .shadow(color: isSelected ? CursorTileChrome.accent(sheetThemeColors).opacity(0.3) : .clear, radius: 10, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(CursorTilePressStyle())
        .hoverEffect(.lift)
        .animation(.spring(duration: 0.35, bounce: 0.3), value: isSelected)
        .accessibilityLabel(Text(effect.displayName))
        .accessibilityHint(Text(effect.description))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The full-width tile for no effect: the same session, jumping plainly.
private struct CursorEffectNoneTile: View {
    let look: CursorStageLook
    let clock: CursorStageClock
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                CursorEffectThumbnail(effect: .none, look: look, clock: clock, offset: 0)
                    .frame(width: 112, height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(CursorEffect.none.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("The cursor jumps without a trail.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if isSelected {
                    CursorEffectCheck()
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .padding(6)
            .padding(.trailing, 8)
            .background(CursorTileChrome.fill(sheetThemeColors), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { CursorTileChrome.border(isSelected: isSelected) }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(CursorTilePressStyle())
        .hoverEffect(.lift)
        .animation(.spring(duration: 0.35, bounce: 0.3), value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

enum CursorTileChrome {
    static func fill(_ colors: SheetThemeColors?) -> Color {
        colors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground)
    }

    static func accent(_ colors: SheetThemeColors?) -> Color {
        colors?.accentColor ?? .accentColor
    }

    @ViewBuilder
    static func border(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.tint, lineWidth: 2)
        } else {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }
}

struct CursorEffectCheck: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 20, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .tint)
            .background(Circle().fill(.white).padding(3))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .accessibilityHidden(true)
    }
}

/// Overlapping paint chips for an effect's colors.
struct CursorEffectSwatches: View {
    let effect: CursorEffect
    let look: CursorStageLook

    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        let chips = effect.swatches(cursor: look.cursor, aurora: look.aurora)
        HStack(spacing: -4) {
            ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                Circle()
                    .fill(chip.color())
                    .frame(width: 12, height: 12)
                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5) }
                    .background(Circle().fill(CursorTileChrome.fill(sheetThemeColors)).padding(-1.5))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A live shell stage at thumbnail size.
private struct CursorEffectThumbnail: View {
    let effect: CursorEffect
    let look: CursorStageLook
    let clock: CursorStageClock
    let offset: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var path: CursorStagePath {
        CursorStagePath(script: .shell, start: -offset)
    }

    /// Reduce Motion holds a frame partway through the second, diagonal jump.
    private var still: Double? {
        reduceMotion ? 1.6 - offset + max(effect.trailDuration, 0.2) * 0.35 : nil
    }

    var body: some View {
        GeometryReader { proxy in
            let margin: CGFloat = 5
            let panel = CGSize(width: max(proxy.size.width - margin * 2, 1), height: max(proxy.size.height - margin * 2, 1))
            CursorStagePlayer(path: path, clock: clock, effect: effect, still: still) { time, frame in
                ZStack {
                    CursorStageAmbience(effect: effect, look: look, time: time, frame: frame, panel: panel,
                                        inset: margin, textInset: 6, script: .shell)
                    CursorStageTerminal(script: .shell, look: look, effect: effect, frame: frame, time: time,
                                        size: panel, inset: 6)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(CursorStageAmbience.rim(effect: effect, look: look, time: time, frame: frame),
                                              lineWidth: 0.75)
                        }
                }
            }
        }
    }
}

// MARK: - Look from settings

extension CursorStageLook {
    init(theme: ThemeManager.ThemeInfo.ThemeColors, cursor manager: CursorManager) {
        let background = PreviewRGB(hex: theme.background) ?? PreviewRGB(0.12, 0.12, 0.18)
        let foreground = PreviewRGB(hex: theme.foreground) ?? PreviewRGB(0.8, 0.84, 0.96)
        let aurora = manager.auroraColors()
        self.init(background: background, foreground: foreground,
                  palette: theme.palette.map { PreviewRGB(hex: $0) ?? foreground },
                  cursor: manager.cursorColor.flatMap(PreviewRGB.init(hex:)) ?? PreviewRGB(hex: theme.cursor) ?? foreground,
                  style: manager.cursorStyle, auroraA: Self.rgb(aurora.primary), auroraB: Self.rgb(aurora.secondary))
        cursorText = manager.cursorTextColor.flatMap(PreviewRGB.init(hex:)) ?? background
        cursorOpacity = manager.cursorOpacity
        thickness = manager.cursorThickness
        height = manager.cursorHeight
        roundness = manager.cursorCornerRadius
        line = manager.cursorLine
        shadow = manager.cursorShadow
        matchesText = manager.cursorColorSource == .matchText
        autoContrast = manager.cursorAutoContrast
    }

    private static func rgb(_ color: Color) -> PreviewRGB {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return PreviewRGB(Double(r), Double(g), Double(b))
    }
}
