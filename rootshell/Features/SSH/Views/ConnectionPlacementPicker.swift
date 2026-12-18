import SwiftUI

enum ConnectionPlacement: CaseIterable, Hashable {
    case newTab, newWindow, splitRight, splitDown, floating

    var displayName: String {
        switch self {
        case .newTab: return String(localized: "Tab")
        case .newWindow: return String(localized: "Window")
        case .splitRight: return String(localized: "Right")
        case .splitDown: return String(localized: "Down")
        case .floating: return String(localized: "Float", comment: "Open a connection in a floating pane")
        }
    }

    var symbol: String {
        switch self {
        case .newTab: return "plus.rectangle.on.rectangle"
        case .newWindow: return "macwindow.badge.plus"
        case .splitRight: return "rectangle.righthalf.inset.filled"
        case .splitDown: return "rectangle.bottomhalf.inset.filled"
        case .floating: return "rectangle.on.rectangle"
        }
    }
}

/// A window with no tiled panes can still hold a floating connection.
enum ConnectionPaneOptions {
    case tabOnly, floating, all

    func choices(includingWindow: Bool) -> [ConnectionPlacement] {
        var result = choices
        if includingWindow { result.insert(.newWindow, at: 1) }
        return result
    }

    var choices: [ConnectionPlacement] {
        switch self {
        case .tabOnly: return [.newTab]
        case .floating: return [.newTab, .floating]
        case .all: return [.newTab, .splitRight, .splitDown, .floating]
        }
    }
}

extension EnvironmentValues {
    @Entry var connectionPaneOptions: ConnectionPaneOptions = .all
}

/// Segmented pickers can truncate before reporting that they no longer fit.
/// Reserve equal slots for the widest localized title, including its insets.
struct ConnectionPlacementPicker: View {
    @Binding var selection: ConnectionPlacement
    let options: [ConnectionPlacement]
    @Environment(\.dynamicTypeSize) private var typeSize

    static func minimumWidth(for titles: [String]) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(44, ceil(widest) + 16) * CGFloat(titles.count)
    }

    private func picker(icons: Bool = false) -> some View {
        Picker("Open As", selection: $selection) {
            ForEach(options, id: \.self) { option in
                if icons {
                    Image(systemName: option.symbol)
                        .accessibilityLabel(Text(option.displayName))
                        .help(Text(option.displayName))
                        .tag(option)
                } else {
                    Text(option.displayName).tag(option)
                }
            }
        }
        .labelsHidden()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                let width = Self.minimumWidth(for: options.map(\.displayName))
                picker().pickerStyle(.segmented)
                    .frame(minWidth: width, idealWidth: width)
                let iconWidth = CGFloat(options.count) * 44
                picker(icons: true).pickerStyle(.segmented)
                    .frame(minWidth: iconWidth, idealWidth: iconWidth)
            }
            LabeledContent("Open As") {
                picker().pickerStyle(.menu)
            }
        }
    }
}
