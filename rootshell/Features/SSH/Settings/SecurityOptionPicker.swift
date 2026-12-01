//
//  SecurityOptionPicker.swift
//  rootshell
//
//  Icon-tile picker shared by Saved Passwords and Known Hosts.
//

import SwiftUI

/// Every option on screen at once as an icon tile, with the chosen one's
/// explanation underneath; the menu picker hid both behind a tap.
struct SecurityOptionPicker<Option: Hashable>: View {
    let title: LocalizedStringKey
    let options: [Option]
    let selection: Option
    let symbol: (Option) -> String
    let name: (Option) -> String
    let detail: (Option) -> String
    let onSelect: (Option) -> Void
    /// Shows the setting's pin tag beside the title when the picker drives a synced setting.
    var pinKey: AnySettingDefinition? = nil

    @Namespace private var pillNamespace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var bounceCounts: [Option: Int] = [:]

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                if let pinKey { SettingPinTag(pinKey) }
            }

            (stacked ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))) {
                ForEach(options, id: \.self) { option in
                    tile(option, stacked: stacked)
                }
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .sensoryFeedback(.selection, trigger: selection)
            .accessibilityRepresentation {
                Picker(title, selection: Binding(get: { selection }, set: onSelect)) {
                    ForEach(options, id: \.self) { option in
                        Text(name(option)).tag(option)
                    }
                }
            }

            // Every explanation laid out at once, only the chosen one visible,
            // so the row keeps its height as the selection moves.
            ZStack(alignment: .topLeading) {
                ForEach(options, id: \.self) { option in
                    Text(detail(option))
                        .opacity(option == selection ? 1 : 0)
                        .accessibilityHidden(option != selection)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .animation(.easeInOut(duration: 0.2), value: selection)
        }
        .padding(.vertical, 6)
    }

    private func tile(_ option: Option, stacked: Bool) -> some View {
        let isSelected = option == selection
        return Button {
            guard !isSelected else { return }
            bounceCounts[option, default: 0] += 1
            withAnimation(.smooth(duration: 0.35)) { onSelect(option) }
        } label: {
            let icon = Image(systemName: symbol(option))
                .font(.title3)
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .symbolEffect(.bounce, value: bounceCounts[option, default: 0])
                .frame(height: 24)
            let label = Text(name(option))
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
            Group {
                if stacked {
                    HStack(spacing: 10) {
                        icon
                        label.multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                } else {
                    VStack(spacing: 5) {
                        icon
                        label
                            .multilineTextAlignment(.center)
                            .lineLimit(2, reservesSpace: true)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(.tint.opacity(0.16))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(.tint.opacity(0.85), lineWidth: 1.5)
                        }
                        .matchedGeometryEffect(id: "pill", in: pillNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
