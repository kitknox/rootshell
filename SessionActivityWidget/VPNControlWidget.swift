//
//  VPNControlWidget.swift
//  SessionActivityWidget
//
//  Home Screen, StandBy and Lock Screen widget that shows one VPN and turns
//  it on and off.
//

import SwiftUI
import WidgetKit

struct VPNControlWidget: Widget {
    let kind = "VPNControlWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: VPNProfileSelectionIntent.self,
            provider: VPNControlTimelineProvider()
        ) { entry in
            VPNControlWidgetView(status: entry.status)
                .containerBackground(for: .widget) {
                    VPNWidgetBackground(isLit: entry.status.isUp)
                }
                .widgetURL(entry.status.url)
        }
        .configurationDisplayName("VPN Control")
        .description("See your VPN or Tailscale connection, and turn it on or off.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct VPNControlWidgetView: View {
    let status: VPNWidgetStatus

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground

    /// White ink only where the lit background is really behind it.
    private var ink: VPNWidgetInk {
        status.isUp && showsBackground && renderingMode == .fullColor ? .lit : .plain
    }

    var body: some View {
        switch family {
        case .accessoryCircular: VPNCircularView(status: status)
        case .accessoryRectangular: VPNRectangularView(status: status)
        case .accessoryInline: VPNInlineView(status: status)
        case .systemMedium: VPNMediumView(status: status, ink: ink, isFullColor: renderingMode == .fullColor)
        default: VPNSmallView(status: status, ink: ink, isFullColor: renderingMode == .fullColor)
        }
    }
}
