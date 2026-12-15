//
//  VPNConnectedHero.swift
//  rootshell
//
//  The active-connection card: identity, live session clock and a spec
//  strip, over a soft glow in the state's hue. Pure view; VPNStatusRow
//  resolves the values.
//

import SwiftUI

struct VPNConnectedHero: View {
    enum Mark {
        case symbol(String)
        case asset(String)
    }

    struct Spec: Identifiable {
        let label: String
        let value: String
        var monospaced = false
        var id: String { label }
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
    var onOpenCapture: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            identity
                .padding(.bottom, 22)

            sessionClock
                .padding(.bottom, specs.isEmpty ? 0 : 14)

            if !specs.isEmpty {
                specStrip
            }

            if let onOpenCapture {
                Button(action: onOpenCapture) {
                    Label(
                        String(localized: "Open Capture", comment: "VPN active card quick action for Local Capture"),
                        systemImage: "waveform.path.ecg"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .padding(.top, 18)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topLeading) { ambientGlow }
    }

    // MARK: - Identity

    private var identity: some View {
        HStack(alignment: .center, spacing: 14) {
            HStack(spacing: 14) {
                markTile

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .contentShape(Rectangle())
            .hostAddressCopyMenu(name: copyName, hostname: copyHostname, ipAddress: copyIPAddress)

            Spacer(minLength: 8)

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
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisconnecting)
        .accessibilityLabel(isDisconnecting
            ? String(localized: "Disconnecting…", comment: "VPN hero button while disconnecting")
            : String(localized: "Disconnect", comment: "VPN hero disconnect button"))
    }

    // MARK: - Session Clock

    private var sessionClock: some View {
        VStack(alignment: .leading, spacing: 4) {
            VPNStatusEyebrow(text: statusText, color: statusColor, isBusy: isBusy)

            if let connectedSince {
                // Formatted by hand: the system timer style lays its digits out unevenly.
                TimelineView(.periodic(from: connectedSince, by: 1)) { context in
                    let elapsed = max(0, Int(context.date.timeIntervalSince(connectedSince)))
                    Text(Self.clockString(elapsed))
                        .font(.system(size: 44, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isDisconnecting ? .secondary : .primary)
                        .accessibilityLabel(String(localized: "Session time", comment: "VPN hero accessibility label for the connected duration"))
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

    private var specStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 0.5)

            HStack(alignment: .top, spacing: 12) {
                ForEach(specs) { spec in
                    VStack(alignment: .leading, spacing: 3) {
                        VPNEyebrowLabel(text: spec.label)
                        Text(spec.value)
                            .font(spec.monospaced
                                  ? .subheadline.weight(.medium).monospaced()
                                  : .subheadline.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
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

/// Small uppercase caption used above values across the active VPN rows.
struct VPNEyebrowLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .tracking(0.9)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

/// Status caption with a softly breathing light.
struct VPNStatusEyebrow: View {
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
                .foregroundStyle(color)
                .lineLimit(1)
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
