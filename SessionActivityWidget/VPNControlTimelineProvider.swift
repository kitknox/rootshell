//
//  VPNControlTimelineProvider.swift
//  SessionActivityWidget
//
//  Timeline provider for the VPN widget. The extension can't ask the system
//  about the VPN, so everything comes from the shared app group files.
//

import WidgetKit

struct VPNControlTimelineEntry: TimelineEntry {
    let date: Date
    let status: VPNWidgetStatus
}

struct VPNControlTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> VPNControlTimelineEntry {
        VPNControlTimelineEntry(date: Date(), status: .sample)
    }

    func snapshot(for configuration: VPNProfileSelectionIntent, in context: Context) async -> VPNControlTimelineEntry {
        let status = VPNWidgetStatus.load(profileID: configuration.profile?.id)
        // The gallery sells the widget better with a connection in it.
        return VPNControlTimelineEntry(
            date: Date(),
            status: context.isPreview && status.phase == .notSetUp ? .sample : status
        )
    }

    func timeline(for configuration: VPNProfileSelectionIntent, in context: Context) async -> Timeline<VPNControlTimelineEntry> {
        let now = Date()
        let status = VPNWidgetStatus.load(profileID: configuration.profile?.id, now: now)
        var entries = [VPNControlTimelineEntry(date: now, status: status)]
        // A transition nobody finishes settles by itself, without a reload.
        if let expires = status.expires, expires > now {
            entries.append(VPNControlTimelineEntry(
                date: expires,
                status: .load(profileID: configuration.profile?.id, now: expires)
            ))
        }
        // State changes reload the widget; this only refreshes the totals.
        let interval: TimeInterval = status.isUp || status.phase == .unavailable ? 15 * 60 : 60 * 60
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(interval)))
    }
}

extension VPNWidgetStatus {
    static var sample: VPNWidgetStatus {
        VPNWidgetStatus(
            name: String(localized: "Home Server", comment: "Sample VPN profile name in the widget gallery"),
            phase: .connected,
            connectedSince: Date(timeIntervalSinceNow: -4_353),
            bytesIn: 1_310_000_000,
            bytesOut: 86_400_000,
            hosts: ["home.example.com"]
        )
    }
}
