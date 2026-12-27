//
//  CursorSettingsView.swift
//  rootshell
//
//  Cursor settings.
//

import SwiftUI

struct CursorSettingsView: View {
    @Bindable private var cursorManager = CursorManager.shared
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stageClock = CursorStageClock()
    @State private var cursorSwiftColor: Color = .white
    @State private var cursorTextSwiftColor: Color = .black
    @State private var hasCursorTextColor = false

    var body: some View {
        List {
            Section {
                CursorEffectStageCard(effect: cursorManager.cursorEffect, look: stageLook, clock: stageClock)
                    .frame(height: 176)
                    // The card stands on the page, like the theme room, not inside a row.
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } footer: {
                if !reduceMotion {
                    Text("Tap the preview to move the cursor.")
                }
            }

            Section {
                CursorShapeGrid(look: stageLook, selection: cursorManager.cursorStyle) { style in
                    cursorManager.cursorStyle = style
                }
                .disabled(SettingFileLock.isReadOnly(Settings.Cursor.style.name))
                .themedRow()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Roundness")
                            .settingRow(Settings.Cursor.cornerRadius)
                        Spacer()
                        Text(cursorManager.cursorCornerRadius, format: .wholePercent)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $cursorManager.cursorCornerRadius, in: 0.0...1.0, step: 0.05) {
                        Text("Roundness")
                    }
                    .disabled(SettingFileLock.isReadOnly(Settings.Cursor.cornerRadius.name))
                }
                .themedRow()

                SettingDescribedToggle(
                    Settings.Cursor.allowShapeChange,
                    isOn: $cursorManager.cursorAllowShapeChange,
                    title: "Let Apps Change Shape",
                    description: "Programs can ask for a block, bar or underline. Editors that draw their own cursor, such as Helix, aren’t affected.")
                .themedRow()
            } header: {
                Text("Shape")
                    .settingRow(Settings.Cursor.style)
            }

            Section {
                NavigationLink {
                    CursorEffectGalleryView()
                        .settingsCloseItem()
                } label: {
                    HStack(spacing: 10) {
                        Text("Cursor Effect")
                            .settingRow(Settings.Cursor.effect)
                        Spacer(minLength: 8)
                        CursorEffectSwatches(effect: cursorManager.cursorEffect, look: stageLook)
                        Text(cursorManager.cursorEffect.displayName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .themedRow()
            } header: {
                Text("Effect")
            } footer: {
                Text(cursorManager.cursorEffect.description)
            }

            Section {
                SettingToggle(Settings.Cursor.blinkEnabled, isOn: $cursorManager.cursorBlinkEnabled, title: "Blinking")
                    .themedRow()

                if cursorManager.cursorBlinkEnabled {
                    Picker(selection: $cursorManager.cursorBlinkMode) {
                        ForEach(CursorBlinkMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    } label: {
                        Text("Blink Style")
                            .settingRow(Settings.Cursor.blinkMode)
                    }
                    .themedRow()
                }
            } header: {
                Text("Animation")
            } footer: {
                if cursorManager.cursorBlinkEnabled && cursorManager.cursorBlinkMode != .normal {
                    Text(cursorManager.cursorBlinkMode.description)
                }
            }

            Section {
                Picker(selection: colorSource) {
                    ForEach(CursorColorSource.allCases, id: \.self) { source in
                        Text(source.displayName).tag(source)
                    }
                } label: {
                    Text("Cursor Color")
                        .settingRow(Settings.Cursor.color)
                }
                .disabled(SettingFileLock.isReadOnly(Settings.Cursor.color.name))
                .themedRow()
                if cursorManager.cursorColorSource == .custom {
                    ColorPicker("Custom Color", selection: $cursorSwiftColor, supportsOpacity: false)
                        .onChange(of: cursorSwiftColor) { _, newValue in
                            cursorManager.cursorColor = newValue.hexString
                        }
                        .disabled(SettingFileLock.isReadOnly(Settings.Cursor.color.name))
                        .themedRow()
                }

                Toggle(isOn: $hasCursorTextColor) {
                    HStack(spacing: 6) {
                        Text("Custom Text Color")
                        SettingPinTag(Settings.Cursor.textColor.erased)
                    }
                }
                .themedRow()
                .settingContextMenu(Settings.Cursor.textColor)
                if hasCursorTextColor {
                    ColorPicker(selection: $cursorTextSwiftColor, supportsOpacity: false) {
                        Text("Text Under Cursor")
                            .settingRow(Settings.Cursor.textColor)
                    }
                    .onChange(of: cursorTextSwiftColor) { _, newValue in
                        cursorManager.cursorTextColor = newValue.hexString
                    }
                    .themedRow()
                }

                SettingDescribedToggle(
                    Settings.Cursor.autoContrast,
                    isOn: $cursorManager.cursorAutoContrast,
                    title: "Keep Cursor Visible",
                    description: "Uses the text color where the cursor would blend into the background.")
                .themedRow()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Opacity")
                            .settingRow(Settings.Cursor.opacity)
                        Spacer()
                        Text(cursorManager.cursorOpacity, format: .wholePercent)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $cursorManager.cursorOpacity, in: 0.0...1.0, step: 0.05) {
                        Text("Opacity")
                    }
                }
                .themedRow()
            } header: {
                Text("Color")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Inactive Cursor")
                        .settingRow(Settings.Cursor.inactiveStyle)
                    CursorInactiveGrid(look: stageLook, selection: cursorManager.cursorInactiveStyle) { style in
                        cursorManager.cursorInactiveStyle = style
                    }
                    .disabled(SettingFileLock.isReadOnly(Settings.Cursor.inactiveStyle.name))
                }
                .padding(.vertical, 4)
                .themedRow()

                SettingDescribedToggle(
                    Settings.Cursor.line,
                    isOn: $cursorManager.cursorLine,
                    title: "Cursor Line",
                    description: "Tints the row the cursor is on, except in full-screen programs.")
                .themedRow()

                SettingDescribedToggle(
                    Settings.Cursor.shadow,
                    isOn: $cursorManager.cursorShadow,
                    title: "Shadow",
                    description: "Helps the cursor stand out over busy backgrounds.")
                .themedRow()
            } header: {
                Text("Visibility")
            } footer: {
                Text("The inactive cursor shows in panes and windows that aren’t focused.")
            }

            Section {
                Stepper(value: $cursorManager.cursorThickness, in: -4...10) {
                    Text("Thickness: \(cursorThicknessLabel)")
                        .settingRow(Settings.Cursor.thickness)
                }
                .themedRow()
                Stepper(value: $cursorManager.cursorHeight, in: -4...10) {
                    Text("Height: \(cursorHeightLabel)")
                        .settingRow(Settings.Cursor.height)
                }
                .themedRow()
            } header: {
                Text("Size Adjustments")
            } footer: {
                Text("Pixel adjustments for cursor dimensions. 0 uses the default size.")
            }

        }
        .themedList()
        .navigationTitle("Cursor")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.cursor]) }
        .onAppear {
            hasCursorTextColor = cursorManager.cursorTextColor != nil
            if cursorManager.cursorColorSource == .custom, let hex = cursorManager.cursorColor, let color = Color(hex: hex) {
                cursorSwiftColor = color
            } else {
                // Custom starts from the color it replaces.
                cursorSwiftColor = stageLook.cursor.color()
            }
            if let hex = cursorManager.cursorTextColor, let color = Color(hex: hex) {
                cursorTextSwiftColor = color
            }
        }
        .onChange(of: hasCursorTextColor) { _, enabled in
            if enabled {
                cursorManager.cursorTextColor = cursorTextSwiftColor.hexString
            } else {
                cursorManager.cursorTextColor = nil
            }
        }
    }

    private var colorSource: Binding<CursorColorSource> {
        Binding {
            cursorManager.cursorColorSource
        } set: { source in
            switch source {
            case .theme: cursorManager.cursorColor = nil
            case .matchText: cursorManager.cursorColor = CursorManager.matchTextColor
            case .custom: cursorManager.cursorColor = cursorSwiftColor.hexString
            }
        }
    }

    private var stageLook: CursorStageLook {
        CursorStageLook(theme: sheetThemeColors?.terminal ?? ThemeManager.shared.currentThemeInfo?.colors ?? .default,
                        cursor: cursorManager)
    }

    private var cursorThicknessLabel: String {
        cursorManager.cursorThickness == 0 ? "Default" : "\(cursorManager.cursorThickness)px"
    }

    private var cursorHeightLabel: String {
        cursorManager.cursorHeight == 0 ? "Default" : "\(cursorManager.cursorHeight)px"
    }
}
