//
//  ConnectionStatusCard.swift
//  rootshell
//
//  Connection identity, elapsed time and live details for VPN and Rex.
//

import SwiftUI

struct ConnectionStatusCard: View {
    enum Mark {
        case symbol(String)
        case asset(String)
    }

    struct Spec: Identifiable {
        let label: String
        let value: String
        var monospaced = false
        var id: String { label }

        static func since(_ date: Date) -> Self {
            let value = Calendar.current.isDateInToday(date)
                ? date.formatted(date: .omitted, time: .shortened)
                : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            return .init(label: String(localized: "Since", comment: "Time the connection started"), value: value)
        }
    }

    struct QuickAction {
        let title: String
        let symbol: String
        let perform: () -> Void
    }

    let mark: Mark
    let title: String
    let subtitle: String?
    let statusText: String
    let statusColor: Color
    let isBusy: Bool
    let isDisconnecting: Bool
    let connectedSince: Date?
    let specs: [Spec]
    var copyName: String? = nil
    var copyHostname: String? = nil
    var copyIPAddress: String? = nil
    var onDisconnect: (() -> Void)? = nil
    var message: String? = nil
    var quickAction: QuickAction? = nil
    var compact = false
    var narrow = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            identity.padding(.bottom, compact ? 14 : 22)

            if compact {
                separator.padding(.bottom, 12)
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    sessionClock
                    if !specs.isEmpty { specStrip }
                }
            } else {
                sessionClock
                if !specs.isEmpty {
                    separator.padding(.top, 14).padding(.bottom, 12)
                    specStrip
                }
            }

            if let message {
                Text(message)
                    .font(.callout)
                    .textSelection(.enabled)
                    .padding(.top, 12)
            }
            if let quickAction {
                Button(action: quickAction.perform) {
                    Label(quickAction.title, systemImage: quickAction.symbol)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .padding(.top, 18)
            }
        }
        .padding(.horizontal, narrow ? 12 : (compact ? 16 : 20))
        .padding(.top, compact ? 14 : 18)
        .padding(.bottom, compact ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topLeading) { ambientGlow }
    }

    // MARK: - Identity

    private var identity: some View {
        HStack(alignment: .center, spacing: narrow ? 4 : 14) {
            HStack(spacing: 14) {
                if !narrow && !dynamicTypeSize.isAccessibilitySize { markTile }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .truncationMode(.middle)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(narrow ? nil : 2)
                    }
                }
            }
            .contentShape(Rectangle())
            .hostAddressCopyMenu(name: copyName, hostname: copyHostname, ipAddress: copyIPAddress)

            Spacer(minLength: 0)

            if let onDisconnect {
                powerButton(action: onDisconnect)
            }
        }
    }

    private var markTile: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            switch mark {
            case .symbol(let name):
                shape.fill(
                    LinearGradient(
                        colors: [statusColor.mix(with: .white, by: 0.12), statusColor.mix(with: .black, by: 0.22)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                Image(systemName: name)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            case .asset(let name):
                shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                Image(name)
                    .renderingMode(.original)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
            }
        }
        .frame(width: 46, height: 46)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.28), .white.opacity(0.0)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        )
        .shadow(color: shadowTint.opacity(colorScheme == .dark ? 0.45 : 0.22), radius: 10, y: 4)
        .accessibilityHidden(true)
    }

    private var shadowTint: Color {
        if case .symbol = mark { return statusColor }
        return .black
    }

    private func powerButton(action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                Circle()
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                if isDisconnecting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "power")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                }
            }
            .frame(width: 40, height: 40)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisconnecting)
        .accessibilityLabel(isDisconnecting
            ? String(localized: "Disconnecting…", comment: "Connection card while disconnecting")
            : String(localized: "Disconnect", comment: "Connection card power button"))
        .help("Disconnect")
    }

    // MARK: - Session Clock

    private var sessionClock: some View {
        VStack(alignment: .leading, spacing: 4) {
            ConnectionStatusLabel(text: statusText, color: statusColor, isBusy: isBusy)

            if let connectedSince {
                // Formatted by hand: the system timer style lays its digits out unevenly.
                TimelineView(.periodic(from: connectedSince, by: 1)) { context in
                    let elapsed = max(0, Int(context.date.timeIntervalSince(connectedSince)))
                    Text(Self.clockString(elapsed))
                        .font(.system(size: compact ? 26 : 44, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isDisconnecting ? .secondary : .primary)
                        .accessibilityLabel(String(localized: "Session time", comment: "Elapsed connection time"))
                        .accessibilityValue(Duration.seconds(elapsed).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)))
                }
            }
        }
    }

    static func clockString(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // MARK: - Spec Strip

    private var separator: some View {
        Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 0.5)
    }

    private func valueFont(for spec: Spec) -> Font {
        if compact { return .system(size: 22, weight: .regular, design: .rounded) }
        let font = Font.subheadline.weight(.medium)
        return spec.monospaced ? font.monospaced() : font
    }

    private var specStrip: some View {
        let layout = narrow || dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            ForEach(specs) { spec in
                VStack(alignment: .leading, spacing: compact ? 6 : 3) {
                    ConnectionMetricLabel(text: spec.label)
                    Text(spec.value)
                        .font(valueFont(for: spec))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: - Ambient Glow

    private var ambientGlow: some View {
        let strength = colorScheme == .dark ? 0.22 : 0.12
        return GeometryReader { proxy in
            let radius = max(proxy.size.width, proxy.size.height) * 0.85
            RadialGradient(
                colors: [statusColor.opacity(strength), statusColor.opacity(strength * 0.35), .clear],
                center: UnitPoint(x: 0.08, y: 0.0),
                startRadius: 0,
                endRadius: radius
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.6), value: statusText)
    }
}

// MARK: - Shared Type Styles

/// Small uppercase caption above a connection metric.
struct ConnectionMetricLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .tracking(0.9)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .minimumScaleFactor(0.8)
            .lineLimit(1)
    }
}

/// Status caption with a softly breathing light.
private struct ConnectionStatusLabel: View {
    let text: String
    let color: Color
    var isBusy = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: 14, height: 14)
                    .blur(radius: 3)
                    .opacity(breathe ? 1 : 0.35)
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            .frame(width: 14, height: 14)

            Text(text)
                .font(.caption.weight(.semibold))
                .tracking(1.1)
                .textCase(.uppercase)
                .themedForeground(color)
                .lineLimit(2)
        }
        .onAppear { startBreathing() }
        .onChange(of: isBusy) { _, _ in startBreathing() }
        .accessibilityElement(children: .combine)
    }

    private func startBreathing() {
        guard !reduceMotion else {
            breathe = true
            return
        }
        breathe = false
        withAnimation(.easeInOut(duration: isBusy ? 0.7 : 2.2).repeatForever(autoreverses: true)) {
            breathe = true
        }
    }
}
