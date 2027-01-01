//
//  PaletteSettingsView.swift
//  rootshell
//
//  Settings → Colors: text contrast, where the 256 colors come from, and a
//  shade for each server, under a scene that shows what each one does.
//

import SwiftUI

struct PaletteSettingsView: View {
    @Bindable private var paletteManager = PaletteManager.shared
    private var themeManager = ThemeManager.shared
    @ObservedObject private var knownHosts = KnownHostsManager.shared
    @Setting(Settings.Theme.hostTint) private var hostTint
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isComparing = false
    @State private var hostID: String?
    @State private var fold = ThemeRoomFold()
    @State private var containerSize = CGSize.zero

    private static let cardInsets = (top: 8.0, bottom: 10.0)

    /// Too short to stack, as on a phone on its side: the scene stands beside the list.
    private var isSideBySide: Bool { containerSize.height < 480 && containerSize.width > containerSize.height * 1.2 }

    /// The scene shrinks as the list scrolls, but stays large enough to show what each choice does.
    private var heights: (expanded: CGFloat, collapsed: CGFloat) {
        let design = ColorCubeScene.designSize
        let natural = (containerSize.width - 32) * design.height / design.width
        let expanded = max(190, min(natural, containerSize.height * 0.46, 360))
        return (expanded, max(170, min(expanded, expanded * 0.66)))
    }

    var body: some View {
        let theme = themeManager.currentThemeInfo
        let base = palette(theme?.colors, paletteManager.extendedPalette)
        let known = HostTintSample.known(knownHosts.allHosts)
        let samples = known.isEmpty ? HostTintSample.examples : known
        let host = hostTint ? samples.first { $0.id == hostID } : nil

        PanelSideRailReader { inRail in
            let trailing: CGFloat = inRail && horizontalSizeClass == .compact ? 0 : 16
            let isSideBySide = isSideBySide, heights = heights
            let insets = Self.cardInsets
            let beside = max(120, containerSize.height - insets.top - insets.bottom)
            // One card in both layouts, so turning the phone keeps the cube as it was.
            ZStack(alignment: .topLeading) {
                list(base: base, theme: theme, samples: samples, host: host, hasKnown: !known.isEmpty)
                    .themeRoomScrolling(fold, inset: isSideBySide ? 0 : heights.expanded + insets.top + insets.bottom,
                                        range: heights.expanded - heights.collapsed)
                    // Beside the list nothing covers rows on their way under the title.
                    .mask { Rectangle().ignoresSafeArea(edges: [.horizontal, .bottom]) }
                    .padding(.leading, isSideBySide ? containerSize.width * 0.46 + 16 : 0)

                ColorCubeCard(
                    look: ColorCubeLook(
                        palette: palette(theme?.colors, paletteManager.extendedPalette, tintedBy: host),
                        improvesContrast: paletteManager.improveTextContrast && !isComparing,
                        host: host?.short),
                    theme: theme, isComparing: isComparing,
                    height: isSideBySide ? beside...beside : heights.collapsed...heights.expanded, fold: fold)
                    .frame(width: isSideBySide ? containerSize.width * 0.46 - 16 : nil)
                    .padding(.leading, 16)
                    .padding(.trailing, isSideBySide ? 0 : trailing)
                    .padding(.top, insets.top)
                    .padding(.bottom, insets.bottom)
                    .background {
                        (sheetThemeColors?.background ?? Color(uiColor: .systemGroupedBackground))
                            .ignoresSafeArea(edges: .top)
                    }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
        }
        .background((sheetThemeColors?.background ?? Color(uiColor: .systemGroupedBackground)).ignoresSafeArea())
        .navigationTitle(String(localized: "Colors", comment: "Settings navigation title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.palette]) }
        .onChange(of: hostTint) { _, isOn in
            // Turning it on shows what it does right away.
            hostID = isOn ? samples.first?.id : nil
        }
    }

    private func list(base: TerminalPalette, theme: ThemeManager.ThemeInfo?, samples: [HostTintSample],
                      host: HostTintSample?, hasKnown: Bool) -> some View {
        List {
            Section {
                SettingToggle(
                    Settings.Palette.improveTextContrast,
                    isOn: $paletteManager.improveTextContrast,
                    title: "Improve Text Contrast",
                    icon: "textformat"
                )
                .listRowSeparator(.hidden)
                .themedRow()

                ReadableTextSamples(palette: base, improves: paletteManager.improveTextContrast, isComparing: $isComparing)
                    .themedRow()
            } header: {
                Text("Readable Text")
            } footer: {
                Text("Brings terminal text and themed labels up to 4.5∶1 contrast, the WCAG AA standard for legible text. Saved theme colors and terminal graphics stay the same.")
            }

            Section {
                SettingToggle(Settings.Theme.hostTint, title: "Tint by Host", icon: "paintpalette")
                    .listRowSeparator(.hidden)
                    .themedRow()

                HostTintSamples(
                    samples: samples, palette: base, improves: paletteManager.improveTextContrast,
                    isOn: hostTint, selection: host?.id
                ) { sample in
                    hostID = hostID == sample.id ? nil : sample.id
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                .themedRow()
            } header: {
                Text("Servers")
            } footer: {
                if !hasKnown {
                    Text("Gives each server its own shade of the theme, from its host key. These are examples until you connect to your own.")
                } else {
                    Text("Gives each server its own shade of the theme, from its host key. Tap one to try it.")
                }
            }

            Section {
                ExtendedPaletteChoices(
                    selection: paletteManager.extendedPalette,
                    improves: paletteManager.improveTextContrast,
                    palette: { palette(theme?.colors, $0) },
                    counterpart: counterpart(of: base),
                    isEnabled: paletteManager.canSelect
                ) { choice in
                    paletteManager.extendedPalette = choice
                }
                .themedRow()
                .settingContextMenu(Settings.Palette.generate)
                .sensoryFeedback(.selection, trigger: paletteManager.extendedPalette)
            } header: {
                HStack(spacing: 6) {
                    Text("256-Color Programs")
                    SettingPinTag(Settings.Palette.generate.erased)
                    SettingPinTag(Settings.Palette.harmonious.erased)
                }
            } footer: {
                if paletteManager.extendedPalette == .themeLightAndDark {
                    Text("For programs that use the 256 numbered colors, as many Vim and tmux setups do. True color programs look the same either way. On light themes, dark shades also turn light.")
                } else {
                    Text("For programs that use the 256 numbered colors, as many Vim and tmux setups do. True color programs look the same either way.")
                }
            }
        }
        .themedList()
    }

    /// The renderer mixes the 256 colors from the background it really has, so a tint goes in first.
    private func palette(_ colors: ThemeManager.ThemeInfo.ThemeColors?, _ extended: TerminalPalette.Extended,
                         tintedBy host: HostTintSample? = nil) -> TerminalPalette {
        let fallback = ThemeRoomPalette(background: "", foreground: "", cursor: "", palette: [])
        let background = colors.flatMap { PreviewRGB(hex: $0.background) } ?? fallback.background
        let foreground = colors.flatMap { PreviewRGB(hex: $0.foreground) } ?? fallback.foreground
        let ansi = (0..<16).map { index in
            colors.flatMap { index < $0.palette.count ? PreviewRGB(hex: $0.palette[index]) : nil } ?? fallback.ansi[index % 8]
        }
        return TerminalPalette(background: host?.background(background) ?? background, foreground: foreground, ansi: ansi, extended: extended)
    }

    /// A light theme beside a dark one, and the other way round: the pair chosen for day and night, if they fit.
    private func counterpart(of palette: TerminalPalette) -> TerminalPalette {
        let key = palette.isLight ? Settings.Theme.dayNightNight : Settings.Theme.dayNightDay
        for name in [SettingsStore.shared.get(key), key.defaultValue] {
            if let theme = themeManager.themeInfo(for: name), theme.isLight != palette.isLight {
                return self.palette(theme.colors, .themeLightAndDark)
            }
        }
        return palette
    }
}
