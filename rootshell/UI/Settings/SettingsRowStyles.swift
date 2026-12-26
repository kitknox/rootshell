//
//  SettingsRowStyles.swift
//  rootshell
//
//  Shared row pieces for the top-level Settings section views.
//

import SwiftUI

/// Icon, title, optional pin tag and trailing summary for a row that opens a page.
struct SettingsHubLabel<Trailing: View>: View {
    let icon: String
    let title: Text
    var pin: SettingPinTag?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(systemName: icon)
            title
            if let pin {
                pin
            }
            Spacer()
            trailing()
        }
    }
}

extension SettingsHubLabel where Trailing == EmptyView {
    init(icon: String, title: Text, pin: SettingPinTag? = nil) {
        self.init(icon: icon, title: title, pin: pin) { EmptyView() }
    }
}

extension SettingsHubLabel where Trailing == SettingsSummaryText {
    init(icon: String, title: Text, pin: SettingPinTag? = nil, value: String) {
        self.init(icon: icon, title: title, pin: pin) { SettingsSummaryText(value: value) }
    }
}

/// One choice in a pushed picker: icon, title, explanation and a checkmark.
struct SettingsOptionRow: View {
    let icon: String
    let title: String
    let detail: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundColor(.accentColor)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .foregroundColor(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .themedRow()
    }
}

/// The secondary value at the trailing edge of a hub row.
struct SettingsSummaryText: View {
    let value: String

    var body: some View {
        Text(value).settingsSummary()
    }
}

extension Text {
    func settingsSummary() -> some View {
        foregroundStyle(.secondary)
            .font(.subheadline)
            .lineLimit(1)
    }
}

extension View {
    /// Explanatory text in its own row under the setting it describes.
    func settingsCaption() -> some View {
        font(.caption)
            .foregroundStyle(.secondary)
            .themedRow()
    }
}

extension String {
    static func settingsOnOff(_ isOn: Bool) -> String {
        isOn
            ? String(localized: "On", comment: "Toggle state: enabled")
            : String(localized: "Off", comment: "Toggle state: disabled")
    }
}
