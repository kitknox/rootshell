//
//  VPNTrafficChart.swift
//  rootshell
//
//  Interactive throughput summary and overlaid area/line chart showing
//  download and upload rates over time from VPNTrafficSnapshot counters.
//

import SwiftUI
import Charts

struct VPNTrafficChart: View {
    let snapshots: [VPNTrafficSnapshot]
    var totalBytesIn: Int64? = nil
    var totalBytesOut: Int64? = nil

    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var window: TimeWindow = .oneMinute
    @State private var selectedDate: Date?
    @Namespace private var pickerNamespace

    enum TimeWindow: String, CaseIterable, Identifiable {
        case oneMinute = "1m"
        case fiveMinutes = "5m"

        var id: String { rawValue }

        var duration: TimeInterval {
            switch self {
            case .oneMinute: 60
            case .fiveMinutes: 300
            }
        }

        var startAxisLabel: String {
            switch self {
            case .oneMinute: "-1m"
            case .fiveMinutes: "-5m"
            }
        }

        var midAxisLabel: String {
            switch self {
            case .oneMinute: "-30s"
            case .fiveMinutes: "-2.5m"
            }
        }
    }

    private static let staleThreshold: TimeInterval = 8

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            chartContent(now: context.date)
        }
    }

    private func chartContent(now referenceDate: Date) -> some View {
        let allRates = Self.computeRates(from: snapshots)
        let latestTimestamp = snapshots.last?.timestamp
        let now = latestTimestamp.map { max(referenceDate, $0) } ?? referenceDate
        let sampleAge = latestTimestamp.map { max(0, now.timeIntervalSince($0)) } ?? 0
        let isStale = latestTimestamp != nil && sampleAge >= Self.staleThreshold

        // Anchor to the latest live sample to avoid jitter between 2s polls,
        // but advance to wall-clock time once updates stall so "Now" stays honest.
        let windowEnd = isStale ? now : (latestTimestamp ?? now)
        let windowStart = windowEnd.addingTimeInterval(-window.duration)
        let windowMid = windowEnd.addingTimeInterval(-window.duration / 2)
        let visibleRates = allRates.filter { $0.date >= windowStart && $0.date <= windowEnd }
        let inspectedRate = selectedDate.flatMap { Self.nearestRate(to: $0, in: visibleRates) }
        let liveRate = isStale ? nil : (visibleRates.last ?? allRates.last)
        let displayedRate = inspectedRate ?? liveRate
        let peakDown = visibleRates.map(\.downloadMbps).max() ?? 0
        let peakUp = visibleRates.map(\.uploadMbps).max() ?? 0

        return VStack(alignment: .leading, spacing: 14) {
            throughputCards(
                downloadMbps: displayedRate?.downloadMbps,
                uploadMbps: displayedRate?.uploadMbps,
                isInspecting: inspectedRate != nil,
                isStale: isStale && inspectedRate == nil
            )

            if visibleRates.isEmpty {
                emptyPlaceholder(staleAge: isStale ? sampleAge : nil)
            } else {
                chart(
                    rates: visibleRates,
                    inspectedRate: inspectedRate,
                    windowStart: windowStart,
                    windowMid: windowMid,
                    windowEnd: windowEnd,
                    peakMbps: max(peakDown, peakUp),
                    showLiveEndpoint: !isStale
                )
                .frame(height: 128)
            }

            chartFooter(
                inspectedRate: inspectedRate,
                windowEnd: windowEnd,
                peakDown: peakDown,
                peakUp: peakUp,
                staleAge: isStale ? sampleAge : nil
            )
        }
        .padding(.vertical, 6)
    }

    /// Download and upload hues: cool and warm-violet, distinct without the
    /// stock blue/orange pairing.
    static let downloadColor = Color(red: 0.24, green: 0.66, blue: 1.0)
    static let uploadColor = Color(red: 0.72, green: 0.48, blue: 1.0)

    // MARK: - Throughput Readouts

    private func throughputCards(
        downloadMbps: Double?,
        uploadMbps: Double?,
        isInspecting: Bool,
        isStale: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            throughputTile(
                title: String(localized: "Download", comment: "VPN throughput card title"),
                systemImage: "arrow.down",
                mbps: isStale ? nil : (downloadMbps ?? 0),
                total: totalBytesIn.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .binary) },
                totalCaption: { String(localized: "\($0) received", comment: "VPN cumulative downloaded bytes caption") },
                color: Self.downloadColor,
                isHighlighted: isInspecting
            )

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(width: 0.5)
                .padding(.horizontal, 16)
                .padding(.vertical, 2)

            throughputTile(
                title: String(localized: "Upload", comment: "VPN throughput card title"),
                systemImage: "arrow.up",
                mbps: isStale ? nil : (uploadMbps ?? 0),
                total: totalBytesOut.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .binary) },
                totalCaption: { String(localized: "\($0) sent", comment: "VPN cumulative uploaded bytes caption") },
                color: Self.uploadColor,
                isHighlighted: isInspecting
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func throughputTile(
        title: String,
        systemImage: String,
        mbps: Double?,
        total: String?,
        totalCaption: (String) -> String,
        color: Color,
        isHighlighted: Bool
    ) -> some View {
        let parts = mbps.map(Self.rateParts)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(color)
                ConnectionMetricLabel(text: title)
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(parts?.value ?? "—")
                    .font(.system(size: 30, weight: .regular, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(mbps == nil ? .secondary : .primary)
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.25), value: parts?.value)
                if let unit = parts?.unit {
                    Text(unit)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isHighlighted ? color : .secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            if let total {
                Text(totalCaption(total))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Chart Footer

    private func chartFooter(
        inspectedRate: TrafficRate?,
        windowEnd: Date,
        peakDown: Double,
        peakUp: Double,
        staleAge: TimeInterval?
    ) -> some View {
        HStack(spacing: 8) {
            if let inspectedRate {
                let ago = max(0, Int(windowEnd.timeIntervalSince(inspectedRate.date).rounded()))
                HStack(spacing: 5) {
                    Text(inspectedRate.date, format: .dateTime.hour().minute().second())
                        .font(.caption.weight(.medium).monospacedDigit())
                    if ago > 0 {
                        Text("\(Self.formatAge(TimeInterval(ago))) ago")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let staleAge {
                HStack(spacing: 5) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.caption2)
                    Text(String(
                        localized: "Stale · \(Self.formatAge(staleAge)) ago",
                        comment: "VPN traffic chart header when sample updates have stalled"
                    ))
                    .font(.caption.weight(.medium).monospacedDigit())
                }
                .foregroundStyle(.orange)
            } else {
                HStack(spacing: 10) {
                    ConnectionMetricLabel(text: String(localized: "Peak", comment: "VPN chart peak throughput prefix"))
                    peakValue(Self.formatRate(peakDown), color: Self.downloadColor, systemImage: "arrow.down")
                    peakValue(Self.formatRate(peakUp), color: Self.uploadColor, systemImage: "arrow.up")
                }
            }

            Spacer(minLength: 4)

            windowPicker
        }
    }

    private func peakValue(_ text: String, color: Color, systemImage: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(color)
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var windowPicker: some View {
        HStack(spacing: 0) {
            ForEach(TimeWindow.allCases) { option in
                let isSelected = window == option
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        window = option
                        selectedDate = nil
                    }
                } label: {
                    Text(option.rawValue)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(minWidth: 30)
                        .padding(.vertical, 4)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.primary.opacity(0.10))
                                    .matchedGeometryEffect(id: "window", in: pickerNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
    }

    // MARK: - Chart

    private func chart(
        rates: [TrafficRate],
        inspectedRate: TrafficRate?,
        windowStart: Date,
        windowMid: Date,
        windowEnd: Date,
        peakMbps: Double,
        showLiveEndpoint: Bool
    ) -> some View {
        let yMax = max(peakMbps * 1.22, 0.1)
        let latestRate = rates.last
        let pointStrokeColor = sheetThemeColors?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground)
        let down = Self.downloadColor
        let up = Self.uploadColor

        let downGradient = LinearGradient(
            colors: [down.opacity(0.34), down.opacity(0.10), down.opacity(0.0)],
            startPoint: .top,
            endPoint: .bottom
        )
        let upGradient = LinearGradient(
            colors: [up.opacity(0.26), up.opacity(0.06), up.opacity(0.0)],
            startPoint: .top,
            endPoint: .bottom
        )

        return Chart {
            ForEach(rates) { rate in
                AreaMark(
                    x: .value("Time", rate.date),
                    yStart: .value("Base", 0.0),
                    yEnd: .value("Mbps", rate.downloadMbps),
                    series: .value("Direction", "Down")
                )
                .foregroundStyle(downGradient)
                .interpolationMethod(.monotone)

                LineMark(
                    x: .value("Time", rate.date),
                    y: .value("Mbps", rate.downloadMbps),
                    series: .value("Direction", "Down")
                )
                .foregroundStyle(down)
                .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
            }

            ForEach(rates) { rate in
                AreaMark(
                    x: .value("Time", rate.date),
                    yStart: .value("Base", 0.0),
                    yEnd: .value("Mbps", rate.uploadMbps),
                    series: .value("Direction", "Up")
                )
                .foregroundStyle(upGradient)
                .interpolationMethod(.monotone)

                LineMark(
                    x: .value("Time", rate.date),
                    y: .value("Mbps", rate.uploadMbps),
                    series: .value("Direction", "Up")
                )
                .foregroundStyle(up)
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
            }

            if let inspectedRate {
                RuleMark(x: .value("Selected", inspectedRate.date))
                    .foregroundStyle(Color.primary.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1))

                endpoint(inspectedRate, value: inspectedRate.downloadMbps, color: down, ring: pointStrokeColor, size: 9)
                endpoint(inspectedRate, value: inspectedRate.uploadMbps, color: up, ring: pointStrokeColor, size: 9)
            } else if showLiveEndpoint, let latestRate {
                endpoint(latestRate, value: latestRate.downloadMbps, color: down, ring: pointStrokeColor, size: 7, halo: true)
                endpoint(latestRate, value: latestRate.uploadMbps, color: up, ring: pointStrokeColor, size: 7, halo: true)
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: windowStart...windowEnd)
        .chartYScale(domain: 0...yMax)
        .chartXSelection(value: $selectedDate)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.primary.opacity(value.index == 0 ? 0.16 : 0.07))
                AxisValueLabel {
                    if let v = value.as(Double.self), v > 0 {
                        Text(Self.formatAxisRate(v))
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: [windowStart, windowMid, windowEnd]) { value in
                AxisValueLabel(anchor: xAxisAnchor(for: value.index)) {
                    Text(xAxisLabel(for: value.index))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func endpoint(
        _ rate: TrafficRate,
        value: Double,
        color: Color,
        ring: Color,
        size: CGFloat,
        halo: Bool = false
    ) -> some ChartContent {
        PointMark(
            x: .value("Time", rate.date),
            y: .value("Mbps", value)
        )
        .symbol {
            ZStack {
                if halo {
                    Circle()
                        .fill(color.opacity(0.25))
                        .frame(width: size * 2.6, height: size * 2.6)
                }
                Circle()
                    .fill(color)
                    .frame(width: size, height: size)
                    .overlay(Circle().stroke(ring, lineWidth: 1.5))
            }
        }
    }

    private func xAxisAnchor(for index: Int) -> UnitPoint {
        switch index {
        case 0: .topLeading
        case 2: .topTrailing
        default: .top
        }
    }

    private func xAxisLabel(for index: Int) -> String {
        switch index {
        case 0: window.startAxisLabel
        case 1: window.midAxisLabel
        default: String(localized: "Now", comment: "VPN traffic chart current time axis label")
        }
    }

    // MARK: - Empty / Warming-up / Stale Placeholder

    private func emptyPlaceholder(staleAge: TimeInterval?) -> some View {
        ZStack {
            VStack(spacing: 0) {
                Spacer()
                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 0.5)
                Spacer()
                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 0.5)
                Spacer()
                Rectangle()
                    .fill(Color.primary.opacity(0.16))
                    .frame(height: 1)
            }
            .padding(.bottom, 16)

            HStack(spacing: 6) {
                if let staleAge {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(String(
                        localized: "No traffic updates for \(Self.formatAge(staleAge))",
                        comment: "VPN chart placeholder when traffic samples are older than the visible window"
                    ))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                    Text(String(localized: "Collecting traffic data…", comment: "VPN chart placeholder while gathering first samples"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .frame(height: 128)
    }

    // MARK: - Rate Computation

    private static func computeRates(from snapshots: [VPNTrafficSnapshot]) -> [TrafficRate] {
        guard snapshots.count >= 2 else { return [] }

        var rates: [TrafficRate] = []
        rates.reserveCapacity(snapshots.count - 1)
        for i in 1..<snapshots.count {
            let prev = snapshots[i - 1]
            let curr = snapshots[i]
            let dt = curr.timestamp.timeIntervalSince(prev.timestamp)
            guard dt > 0 else { continue }

            let downDelta = max(0, curr.bytesIn - prev.bytesIn)
            let upDelta = max(0, curr.bytesOut - prev.bytesOut)

            // Convert bytes/sec to megabits/sec (bytes * 8 / 1_000_000)
            let downMbps = (Double(downDelta) / dt) * 8.0 / 1_000_000.0
            let upMbps = (Double(upDelta) / dt) * 8.0 / 1_000_000.0

            rates.append(TrafficRate(
                date: curr.timestamp,
                downloadMbps: downMbps,
                uploadMbps: upMbps
            ))
        }
        return rates
    }

    private static func nearestRate(to date: Date, in rates: [TrafficRate]) -> TrafficRate? {
        rates.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    // MARK: - Formatting

    static func formatRate(_ mbps: Double) -> String {
        let parts = rateParts(mbps)
        return "\(parts.value) \(parts.unit)"
    }

    nonisolated static func rateParts(_ mbps: Double) -> (value: String, unit: String) {
        if mbps < 0.001 {
            return ("0", "Kbps")
        } else if mbps < 1 {
            return (String(format: "%.0f", mbps * 1000), "Kbps")
        } else if mbps < 10 {
            return (String(format: "%.1f", mbps), "Mbps")
        } else if mbps < 1000 {
            return (String(format: "%.0f", mbps), "Mbps")
        } else {
            return (String(format: "%.2f", mbps / 1000), "Gbps")
        }
    }

    static func formatAxisRate(_ mbps: Double) -> String {
        if mbps < 0.001 {
            return "0"
        } else if mbps < 1 {
            return String(format: "%.0fK", mbps * 1000)
        } else if mbps < 10 {
            return String(format: "%.1fM", mbps)
        } else if mbps < 1000 {
            return String(format: "%.0fM", mbps)
        } else {
            return String(format: "%.1fG", mbps / 1000)
        }
    }
    static func formatAge(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 {
            return "\(total)s"
        }
        let minutes = total / 60
        let rem = total % 60
        return rem == 0 ? "\(minutes)m" : "\(minutes)m \(rem)s"
    }
}

// MARK: - Models

private struct TrafficRate: Identifiable {
    let date: Date
    let downloadMbps: Double
    let uploadMbps: Double

    var id: Date { date }
}
