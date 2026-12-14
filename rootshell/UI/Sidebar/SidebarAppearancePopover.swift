//
//  SidebarAppearancePopover.swift
//  rootshell
//
//  Text size, button size and row layout for the tab sidebar.
//

import SwiftUI

struct SidebarAppearancePopover: View {
    let accentTint: Color

    @Environment(\.themeLabels) private var labels

    @Setting(Settings.Sidebar.textSize) private var textSize
    @Setting(Settings.Sidebar.buttonSize) private var buttonSize
    @Setting(Settings.Sidebar.density) private var density
    @Setting(Settings.Sidebar.agentRowStyle) private var agentRowStyle
    @Setting(Settings.Sidebar.rowLines) private var titleLines

    private var isDefault: Bool {
        textSize == Settings.Sidebar.textSize.defaultValue
            && buttonSize == Settings.Sidebar.buttonSize.defaultValue
            && density == Settings.Sidebar.density.defaultValue
            && agentRowStyle == Settings.Sidebar.agentRowStyle.defaultValue
            && titleLines == Settings.Sidebar.rowLines.defaultValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    title("Text Size")
                    Spacer()
                    Text("\(Int(textSize.rounded())) pt")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundColor(labels?.detail ?? .secondary)
                }
                HStack(spacing: 10) {
                    Image(systemName: "textformat.size.smaller")
                        .foregroundColor(labels?.detail ?? .secondary)
                    Slider(value: $textSize, in: SidebarTextSize.range, step: 1)
                        .accessibilityLabel("Text Size")
                    Image(systemName: "textformat.size.larger")
                        .foregroundColor(labels?.detail ?? .secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    title("Button Size")
                    Spacer()
                    Text("\(Int(buttonSize.rounded())) pt")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundColor(labels?.detail ?? .secondary)
                }
                SidebarButtonSizeSlider(size: $buttonSize)
                    .foregroundColor(labels?.detail ?? .secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                title("Density")
                Picker("Density", selection: $density) {
                    ForEach(SidebarDensity.allCases, id: \.self) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                title("Agent Rows")
                Picker("Agent Rows", selection: $agentRowStyle) {
                    ForEach(SidebarAgentRowStyle.allCases, id: \.self) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Stepper(value: $titleLines, in: 1...3) {
                HStack {
                    title("Title Lines")
                    Spacer()
                    Text("\(titleLines)")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundColor(labels?.detail ?? .secondary)
                }
            }

            Divider()

            Button("Reset to Defaults") {
                _textSize.reset()
                _buttonSize.reset()
                _density.reset()
                _agentRowStyle.reset()
                _titleLines.reset()
            }
            .font(.system(size: 13))
            .disabled(isDefault)
        }
        .padding(14)
        .frame(width: 300)
        .tint(accentTint)
        .foregroundColor(labels?.primary)
        // The UIKit popover has its own clear hosting view.
        .background(labels?.background ?? .clear)
        .optionalColorSchemeEnvironment(labels?.scheme)
    }

    private func title(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.system(size: 13, weight: .semibold))
    }
}

struct SidebarButtonSizeSlider: View {
    @Binding var size: Double

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square")
                .font(.system(size: 12))
                .accessibilityHidden(true)
            Slider(value: $size, in: SidebarButtonSize.range, step: 1)
                .accessibilityLabel("Button Size")
                .accessibilityValue("\(Int(size.rounded())) pt")
            Image(systemName: "square")
                .font(.system(size: 18))
                .accessibilityHidden(true)
        }
    }
}
