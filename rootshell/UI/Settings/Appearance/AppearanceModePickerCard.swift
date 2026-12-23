//
//  AppearanceModePickerCard.swift
//  rootshell
//
//  Shared illustrated appearance picker for app and browser settings.
//

import SwiftUI

protocol AppearancePickerMode: SettingValue, Hashable {
    var displayName: String { get }
    var pickerStyle: AppearancePickerStyle { get }
    func isDark(themeIsDark: Bool?, systemIsDark: Bool) -> Bool
}

extension AppearanceManager.AppearanceMode: AppearancePickerMode {
    var pickerStyle: AppearancePickerStyle {
        switch self {
        case .light: .light
        case .dark: .dark
        case .automatic: .system
        }
    }

    func isDark(themeIsDark: Bool?, systemIsDark: Bool) -> Bool {
        colorScheme.map { $0 == .dark } ?? systemIsDark
    }
}

extension BrowserAppearanceMode: AppearancePickerMode {
    var pickerStyle: AppearancePickerStyle {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: .system
        case .theme: .theme
        }
    }
}

// MARK: - Card

/// The cottage by the lake, by day or by night, above a segmented mode control and a caption.
struct AppearanceModePickerCard<Mode: AppearancePickerMode>: View {
    let setting: SettingKey<Mode>
    @Binding var selection: Mode
    let modes: [Mode]

    @Environment(\.sheetThemeColors) private var sheetColors
    @State private var systemIsDark = SystemAppearanceProbe.currentSceneIsDark()
    @State private var width: CGFloat = 361

    private var themeIsDark: Bool? {
        guard selection.pickerStyle == .theme,
              let colors = sheetColors?.terminal ?? ThemeManager.shared.currentThemeInfo?.colors,
              let derived = ThemeUIColorDerivation.derive(from: colors) else { return nil }
        return !derived.isLight
    }

    var body: some View {
        let showsNight = selection.isDark(themeIsDark: themeIsDark, systemIsDark: systemIsDark)
        VStack(spacing: 14) {
            AppearanceLandscapeView(isNight: showsNight, followsSystem: selection.pickerStyle == .system)
                .frame(maxWidth: .infinity)
                .frame(height: min(max(width * 0.56, 190), 320))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
                .background { SystemAppearanceProbe(isDark: $systemIsDark) }
                .accessibilityHidden(true)
                .settingContextMenu(setting)

            AppearanceModeSegmentedControl(title: setting.title, selection: $selection, modes: modes)

            // Every caption is laid out so the row height never changes between
            // modes; a resizing list row shifts the whole card mid-animation.
            ZStack {
                ForEach(modes, id: \.self) { candidate in
                    Text(candidate.pickerStyle.caption)
                        .opacity(candidate == selection ? 1 : 0)
                        .accessibilityHidden(candidate != selection)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: 0.25), value: selection)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Segmented control

private struct AppearanceModeSegmentedControl<Mode: AppearancePickerMode>: View {
    let title: String
    @Binding var selection: Mode
    let modes: [Mode]

    @Namespace private var pillNamespace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var bounceCounts: [Mode: Int] = [:]

    var body: some View {
        controls
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
            )
            .sensoryFeedback(.selection, trigger: selection)
            .accessibilityRepresentation {
                Picker(title, selection: $selection) {
                    ForEach(modes, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
    }

    @ViewBuilder private var controls: some View {
        if dynamicTypeSize.isAccessibilitySize {
            column
        } else if modes.count == 4 {
            ViewThatFits(in: .horizontal) {
                row(modes[...])
                VStack(spacing: 4) {
                    row(modes.prefix(2))
                    row(modes.suffix(2))
                }
                column
            }
        } else {
            ViewThatFits(in: .horizontal) {
                row(modes[...])
                column
            }
        }
    }

    private var column: some View {
        VStack(spacing: 4) {
            ForEach(modes, id: \.self) { segment($0) }
        }
    }

    private func row(_ options: ArraySlice<Mode>) -> some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { segment($0) }
        }
    }

    private func segment(_ mode: Mode) -> some View {
        let isSelected = mode == selection
        let accent = mode.pickerStyle.accent

        return Button {
            guard mode != selection else { return }
            bounceCounts[mode, default: 0] += 1
            withAnimation(.smooth(duration: 0.35)) { selection = mode }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: mode.pickerStyle.symbol)
                    .foregroundStyle(isSelected ? accent : Color.secondary)
                    .symbolEffect(.bounce, value: bounceCounts[mode, default: 0])
                Text(mode.displayName)
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .padding(.horizontal, 6)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(accent.opacity(0.16))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(accent.opacity(0.85), lineWidth: 1.5)
                        }
                        .shadow(color: accent.opacity(0.25), radius: 6)
                        .matchedGeometryEffect(id: "pill", in: pillNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

enum AppearancePickerStyle {
    case light, dark, system, theme

    var symbol: String {
        switch self {
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        case .system: "circle.lefthalf.filled"
        case .theme: "paintpalette.fill"
        }
    }

    var accent: Color {
        switch self {
        case .light: Color(red: 0.96, green: 0.66, blue: 0.12)
        case .dark: Color(red: 0.42, green: 0.45, blue: 1.0)
        case .system: Color(red: 0.62, green: 0.42, blue: 0.95)
        case .theme: .teal
        }
    }

    var caption: String {
        switch self {
        case .light:
            String(localized: "Light appearance stays on, day and night.", comment: "Appearance mode picker caption")
        case .dark:
            String(localized: "Dark appearance stays on, day and night.", comment: "Appearance mode picker caption")
        case .theme:
            String(localized: "Follows the terminal theme in each tab.", comment: "Browser appearance mode picker caption")
        case .system:
            String(localized: "Follows the system appearance as it switches between light and dark.", comment: "Appearance mode picker caption")
        }
    }
}
