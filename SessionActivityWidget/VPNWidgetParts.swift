//
//  VPNWidgetParts.swift
//  SessionActivityWidget
//
//  Pieces shared by the VPN widget sizes: background, power control, mark,
//  uptime and the route.
//

import SwiftUI
import WidgetKit

// MARK: - Color

/// Text and line colors for the lit tile, or for whatever the system draws on.
struct VPNWidgetInk {
    let isLit: Bool
    let primary: AnyShapeStyle
    let secondary: AnyShapeStyle
    let line: AnyShapeStyle
    let attention: AnyShapeStyle

    static let lit = VPNWidgetInk(
        isLit: true,
        primary: AnyShapeStyle(.white),
        secondary: AnyShapeStyle(.white.opacity(0.78)),
        line: AnyShapeStyle(.white.opacity(0.9)),
        attention: AnyShapeStyle(.white)
    )
    static let plain = VPNWidgetInk(
        isLit: false,
        primary: AnyShapeStyle(.primary),
        secondary: AnyShapeStyle(.secondary),
        line: AnyShapeStyle(.tertiary),
        attention: AnyShapeStyle(VPNAttentionStyle())
    )
}

/// System orange is too faint for text on a light tile.
private struct VPNAttentionStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? .orange : Color(red: 0.75, green: 0.34, blue: 0)
    }
}

enum VPNWidgetPalette {
    static let top = Color(red: 0.07, green: 0.52, blue: 0.37)
    static let bottom = Color(red: 0.02, green: 0.29, blue: 0.29)
}

struct VPNWidgetBackground: View {
    let isLit: Bool

    var body: some View {
        if isLit {
            ZStack {
                LinearGradient(
                    colors: [VPNWidgetPalette.top, VPNWidgetPalette.bottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
                // Light spilling from the power control.
                RadialGradient(
                    colors: [.white.opacity(0.22), .clear],
                    center: UnitPoint(x: 0.88, y: 0.1),
                    startRadius: 0,
                    endRadius: 150
                )
            }
        } else {
            Rectangle().fill(.background)
        }
    }
}

// MARK: - Power

/// The one control, always in the same corner.
struct VPNPowerControl: View {
    let status: VPNWidgetStatus
    let ink: VPNWidgetInk
    let isFullColor: Bool
    let size: CGFloat

    var body: some View {
        switch status.control {
        case .toggle(let isOn):
            Toggle(isOn: isOn, intent: status.toggleIntent(isOn: isOn)) { Text(status.name) }
                .toggleStyle(VPNPowerToggleStyle(isLit: ink.isLit, isFullColor: isFullColor, size: size))
                .widgetAccentable()
        case .openApp:
            // Not a button: the whole tile opens the app.
            VPNPowerFace(symbol: openSymbol, isOn: status.isUp, isLit: ink.isLit, isFullColor: isFullColor, size: size)
                .widgetAccentable()
                .accessibilityHidden(true)
        }
    }

    private var openSymbol: String {
        switch status.phase {
        case .signIn, .approval: "person.fill"
        case .notSetUp: "plus"
        case .needsApp: "arrow.up.forward"
        default: "power"
        }
    }
}

/// Flips the moment it is tapped, before the intent has done anything.
struct VPNPowerToggleStyle: ToggleStyle {
    let isLit: Bool
    let isFullColor: Bool
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        VPNPowerFace(symbol: "power", isOn: configuration.isOn, isLit: isLit, isFullColor: isFullColor, size: size)
            .contentShape(Circle())
    }
}

struct VPNPowerFace: View {
    let symbol: String
    let isOn: Bool
    let isLit: Bool
    let isFullColor: Bool
    let size: CGFloat

    var body: some View {
        if isOn, !isFullColor {
            // Tinted and clear Home Screens drop color, so "on" is a solid
            // disc with the symbol cut out of it.
            Image(systemName: "\(symbol).circle.fill")
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(glyph)
                .frame(width: size, height: size)
                .background(plate, in: Circle())
        }
    }

    private var glyph: AnyShapeStyle {
        guard isFullColor else { return AnyShapeStyle(.primary) }
        if isLit { return AnyShapeStyle(isOn ? VPNWidgetPalette.bottom : .white) }
        return isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)
    }

    private var plate: AnyShapeStyle {
        guard isFullColor else { return AnyShapeStyle(.primary.opacity(0.12)) }
        if isLit { return AnyShapeStyle(.white.opacity(isOn ? 1 : 0.2)) }
        return isOn ? AnyShapeStyle(VPNWidgetPalette.top) : AnyShapeStyle(.primary.opacity(0.08))
    }
}

extension VPNWidgetStatus {
    func toggleIntent(isOn: Bool) -> ToggleVPNIntent {
        ToggleVPNIntent(profileID: profileID?.uuidString ?? "", value: !isOn)
    }
}

// MARK: - Mark

/// Tailscale's dots, or a symbol for the profile's own tunnel.
struct VPNMark: View {
    let kind: VPNWidgetStatus.Kind
    let ink: VPNWidgetInk
    let size: CGFloat

    var body: some View {
        Group {
            if case .tailscale = kind {
                VPNTailscaleDots()
                    .padding(size * 0.06)
            } else {
                Image(systemName: kind == .capture ? "waveform.path.ecg" : "lock.shield.fill")
                    .resizable()
                    .scaledToFit()
            }
        }
        .foregroundStyle(ink.primary)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct VPNTailscaleDots: View {
    /// Tailscale's mark: the middle row and the center bottom dot are solid.
    private static let solid: Set<Int> = [3, 4, 5, 7]

    var body: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        Circle().opacity(Self.solid.contains(row * 3 + column) ? 1 : 0.3)
                    }
                }
            }
        }
    }
}

// MARK: - Uptime

struct VPNUptime: View {
    let since: Date

    var body: some View {
        Text(since, style: .timer)
            .monospacedDigit()
            .multilineTextAlignment(.leading)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(Text("Connected for \(Text(since, style: .relative))", comment: "VPN widget: how long the VPN has been up"))
    }
}

// MARK: - Route

/// The path traffic takes: this device (or just rootshell), any jump hosts,
/// and where it comes out. Solid while the VPN is on.
struct VPNRouteLine: View {
    let status: VPNWidgetStatus
    let ink: VPNWidgetInk

    private struct Stop {
        let symbol: String
        let label: String
    }

    private var stops: [Stop] {
        [origin] + middle + [destination]
    }

    private var origin: Stop {
        if status.kind == .tailscale(.rootshellOnly) {
            return Stop(symbol: "terminal.fill", label: "rootshell")
        }
        return VPNWidgetDevice.isPad
            ? Stop(symbol: "ipad", label: "iPad")
            : Stop(symbol: "iphone", label: "iPhone")
    }

    private var middle: [Stop] {
        guard status.kind == .server, status.hosts.count > 1 else { return [] }
        let jumps = status.hosts.dropLast()
        return [Stop(
            symbol: "arrow.triangle.turn.up.right.diamond.fill",
            label: jumps.count == 1
                ? Self.shortName(jumps[0])
                : String(localized: "\(jumps.count) jump hosts", comment: "VPN widget route: number of SSH jump hosts between the device and the server")
        )]
    }

    private var destination: Stop {
        switch status.kind {
        case .server:
            let host = status.hosts.last ?? status.name
            return Stop(symbol: "server.rack", label: status.hosts.count > 1 ? Self.shortName(host) : host)
        case .capture:
            return Stop(symbol: "globe", label: String(localized: "Internet", comment: "VPN widget route: traffic goes straight out"))
        case .tailscale:
            let tailnet = String(localized: "Tailnet", comment: "VPN widget route: the user's Tailscale network")
            if let egress = status.egressName {
                return Stop(symbol: "point.3.connected.trianglepath.dotted", label: "\(tailnet) + \(egress)")
            }
            if status.usesExitNode {
                return Stop(
                    symbol: "point.3.connected.trianglepath.dotted",
                    label: String(localized: "Tailnet + exit node", comment: "VPN widget route: Tailscale with an exit node")
                )
            }
            return Stop(symbol: "point.3.connected.trianglepath.dotted", label: tailnet)
        }
    }

    /// Three labels only fit without their domains. Addresses stay whole.
    private static func shortName(_ host: String) -> String {
        guard host.contains(where: \.isLetter), !host.contains(":") else { return host }
        return host.split(separator: ".").first.map(String.init) ?? host
    }

    var body: some View {
        let stops = stops
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                ForEach(stops.indices, id: \.self) { index in
                    if index > 0 { segment }
                    Image(systemName: stops[index].symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(status.isUp ? ink.primary : ink.secondary)
                        .frame(height: 16)
                }
            }
            HStack(spacing: 8) {
                ForEach(stops.indices, id: \.self) { index in
                    // Two stops share the width as needed; three line up with their symbols.
                    Text(stops[index].label)
                        .frame(
                            maxWidth: stops.count == 2 && index == 0 ? nil : .infinity,
                            alignment: alignment(index, of: stops.count)
                        )
                        .layoutPriority(stops.count == 2 && index == 0 ? 1 : 0)
                }
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(ink.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Route", comment: "VPN widget: the path traffic takes"))
        .accessibilityValue(Text(stops.map(\.label).joined(separator: ", ")))
    }

    private var segment: some View {
        VPNRouteSegment()
            .stroke(
                ink.line,
                style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: status.isUp ? [] : [1, 6])
            )
            .frame(height: 2)
    }

    private func alignment(_ index: Int, of count: Int) -> Alignment {
        index == 0 ? .leading : index == count - 1 ? .trailing : .center
    }
}

private struct VPNRouteSegment: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}
