//
//  ScreenSharingSettingsRows.swift
//  rootshell
//
//  Row pieces shared by the Screen Sharing settings pages.
//

import SwiftUI

/// A menu picker laid out like `SettingDescribedToggle`.
struct ScreenSharingPickerRow<Value: SettingValue & Hashable>: View {
    private let key: SettingKey<Value>
    private let title: LocalizedStringKey
    private let icon: String?
    private let options: [Value]
    private let label: (Value) -> String
    private let caption: LocalizedStringKey?
    @Setting private var value: Value

    init(_ key: SettingKey<Value>, title: LocalizedStringKey, icon: String? = nil,
         options: [Value], label: @escaping (Value) -> String, caption: LocalizedStringKey? = nil) {
        self.key = key
        self.title = title
        self.icon = icon
        self.options = options
        self.label = label
        self.caption = caption
        _value = Setting(key)
    }

    var body: some View {
        Group {
            if let caption {
                HStack(spacing: 12) {
                    if let icon {
                        SettingsIcon(systemName: icon)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        titleLabel
                            .accessibilityHidden(true)
                        Text(caption)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 0)
                    // A picker that owns the row drops its value below a long caption.
                    picker { Text(title) }
                        .labelsHidden()
                        .fixedSize()
                }
            } else {
                picker {
                    HStack(spacing: 12) {
                        if let icon {
                            SettingsIcon(systemName: icon)
                        }
                        titleLabel
                    }
                }
            }
        }
        .disabled(SettingFileLock.isReadOnly(key.name))
        .settingContextMenu(key)
    }

    private var titleLabel: some View {
        HStack(spacing: 6) {
            Text(title)
                .layoutPriority(1)
            SettingPinTag(key.erased)
        }
    }

    private func picker(@ViewBuilder label content: () -> some View) -> some View {
        Picker(selection: $value) {
            ForEach(options, id: \.self) { option in
                Text(label(option)).tag(option)
            }
        } label: {
            content()
        }
        .pickerStyle(.menu)
    }
}

/// Title and current value over a slider, with an optional caption.
struct ScreenSharingSliderRow: View {
    private let key: SettingKey<Double>
    private let title: LocalizedStringKey
    private let range: ClosedRange<Double>
    private let step: Double
    private let valueText: String
    private let caption: LocalizedStringKey?
    @Setting private var value: Double

    init(_ key: SettingKey<Double>, title: LocalizedStringKey, range: ClosedRange<Double>, step: Double,
         value valueText: String, caption: LocalizedStringKey? = nil) {
        self.key = key
        self.title = title
        self.range = range
        self.step = step
        self.valueText = valueText
        self.caption = caption
        _value = Setting(key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                    SettingPinTag(key.erased)
                    Spacer()
                    Text(valueText)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Slider(value: $value, in: range, step: step) {
                Text(title)
            }
            .accessibilityValue(valueText)
        }
        .padding(.vertical, 4)
        .disabled(SettingFileLock.isReadOnly(key.name))
        .settingContextMenu(key)
    }
}

/// What each touch gesture does on the remote computer, one per line.
struct ScreenSharingGestureTable: View {
    struct Row: Identifiable {
        var id: String { gesture.key }
        let gesture: LocalizedStringResource
        let action: LocalizedStringResource

        init(_ gesture: LocalizedStringResource, _ action: LocalizedStringResource) {
            self.gesture = gesture
            self.action = action
        }
    }

    let rows: [Row]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.gesture)
                        .themedDetail()
                    Spacer(minLength: 0)
                    Text(row.action)
                        .multilineTextAlignment(.trailing)
                        .contentTransition(.opacity)
                }
                .font(.subheadline)
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)

                if row.id != rows.last?.id {
                    Divider()
                }
            }
        }
    }
}
