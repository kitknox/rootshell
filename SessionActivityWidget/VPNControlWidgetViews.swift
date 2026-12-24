//
//  VPNControlWidgetViews.swift
//  SessionActivityWidget
//
//  The VPN widget at each size. The tile lights up while the VPN is on.
//

import SwiftUI
import WidgetKit

// MARK: - Small

struct VPNSmallView: View {
    let status: VPNWidgetStatus
    let ink: VPNWidgetInk
    let isFullColor: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VPNMark(kind: status.kind, ink: ink, size: 26)
                    .padding(.top, 2)
                Spacer(minLength: 8)
                VPNPowerControl(status: status, ink: ink, isFullColor: isFullColor, size: 44)
            }

            Spacer(minLength: 6)

            Text(status.name)
                .font(.headline)
                .foregroundStyle(ink.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Text(status.title)
                .font(.subheadline)
                .foregroundStyle(status.needsAttention ? ink.attention : ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let since = status.connectedSince {
                VPNUptime(since: since)
                    .font(.system(.title3, design: .rounded).weight(.medium))
                    .foregroundStyle(ink.primary)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Medium

struct VPNMediumView: View {
    let status: VPNWidgetStatus
    let ink: VPNWidgetInk
    let isFullColor: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VPNMark(kind: status.kind, ink: ink, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(status.name)
                        .font(.headline)
                        .foregroundStyle(ink.primary)
                    Text(status.title)
                        .font(.subheadline)
                        .foregroundStyle(status.needsAttention ? ink.attention : ink.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                VPNPowerControl(status: status, ink: ink, isFullColor: isFullColor, size: 44)
            }

            Spacer(minLength: 4)

            if let since = status.connectedSince {
                VPNSessionLine(since: since, bytesIn: status.bytesIn, bytesOut: status.bytesOut, ink: ink)
            } else if let explanation = status.explanation {
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(ink.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.9)
            }

            if status.phase != .notSetUp, status.phase != .unavailable {
                Spacer(minLength: 4)
                VPNRouteLine(status: status, ink: ink)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// Uptime and traffic on one line.
private struct VPNSessionLine: View {
    let since: Date
    let bytesIn: Int64?
    let bytesOut: Int64?
    let ink: VPNWidgetInk

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            VPNUptime(since: since)
                .font(.system(.title2, design: .rounded).weight(.medium))
                .foregroundStyle(ink.primary)
            if let bytesIn, let bytesOut {
                traffic("arrow.down", bytesIn, label: "Received")
                traffic("arrow.up", bytesOut, label: "Sent")
            }
        }
        .lineLimit(1)
    }

    private func traffic(_ symbol: String, _ bytes: Int64, label: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption2.weight(.bold))
                .foregroundStyle(ink.secondary)
            Text(bytes, format: .byteCount(style: .binary))
                .font(.system(.subheadline, design: .rounded).weight(.medium))
                .monospacedDigit()
                .foregroundStyle(ink.primary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(Text(bytes, format: .byteCount(style: .binary)))
    }
}

// MARK: - Lock Screen

struct VPNCircularView: View {
    let status: VPNWidgetStatus

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if case .toggle(let isOn) = status.control {
                Toggle(isOn: isOn, intent: status.toggleIntent(isOn: isOn)) { Text(status.name) }
                    .toggleStyle(VPNAccessoryToggleStyle(isOn: isOn, symbol: status.symbol))
            } else {
                Image(systemName: status.symbol)
                    .font(.title2.weight(.semibold))
            }
        }
        .widgetAccentable()
        .accessibilityLabel(Text(status.name))
        .accessibilityValue(Text(status.title))
    }
}

struct VPNRectangularView: View {
    let status: VPNWidgetStatus

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: status.symbol)
                    Text(status.name)
                }
                .font(.headline)
                .widgetAccentable()
                Text(status.title)
                    .font(.subheadline)
                if let since = status.connectedSince {
                    VPNUptime(since: since)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

struct VPNInlineView: View {
    let status: VPNWidgetStatus

    var body: some View {
        Label {
            Text("\(status.name): \(Text(status.title))", comment: "Lock Screen VPN widget: profile name, then its status")
        } icon: {
            Image(systemName: status.symbol)
        }
    }
}

private struct VPNAccessoryToggleStyle: ToggleStyle {
    /// The state `symbol` stands for; a tap gets ahead of it.
    let isOn: Bool
    let symbol: String

    func makeBody(configuration: Configuration) -> some View {
        Image(systemName: configuration.isOn == isOn ? symbol : configuration.isOn ? "lock.shield.fill" : "shield.slash")
            .font(.title2.weight(.semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Circle())
    }
}
