import SwiftUI

enum ConnectionPlacement: CaseIterable, Hashable {
    case newTab, splitRight, splitDown, floating

    var displayName: String {
        switch self {
        case .newTab: return String(localized: "New Tab")
        case .splitRight: return String(localized: "Right")
        case .splitDown: return String(localized: "Down")
        case .floating: return String(localized: "Float", comment: "Open a connection in a floating pane")
        }
    }
}

/// A window with no tiled panes can still hold a floating connection.
enum ConnectionPaneOptions {
    case tabOnly, floating, all

    var choices: [ConnectionPlacement] {
        switch self {
        case .tabOnly: return [.newTab]
        case .floating: return [.newTab, .floating]
        case .all: return ConnectionPlacement.allCases
        }
    }
}

extension EnvironmentValues {
    @Entry var connectionPaneOptions: ConnectionPaneOptions = .all
}

/// Segmented pickers can truncate before reporting that they no longer fit.
/// Reserve equal slots for the widest localized title, including its insets.
struct ConnectionPlacementPicker<Option: Hashable>: View {
    @Binding var selection: Option
    let options: [Option]
    let title: (Option) -> String
    @Environment(\.dynamicTypeSize) private var typeSize

    static func minimumWidth(for titles: [String]) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(44, ceil(widest) + 16) * CGFloat(titles.count)
    }

    private var picker: some View {
        Picker("Open As", selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(title(option)).tag(option)
            }
        }
        .labelsHidden()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                picker.pickerStyle(.segmented)
                    .frame(minWidth: Self.minimumWidth(for: options.map(title)))
            }
            LabeledContent("Open As") {
                picker.pickerStyle(.menu)
            }
        }
    }
}
