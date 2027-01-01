//
//  AgentUsageGrokReport.swift
//  rootshell
//
//  Parses `grok usage --json`, followed by `grok whoami --format json`, into
//  a usage snapshot. The plan has one limit, weekly or monthly.
//

import Foundation

nonisolated enum AgentUsageGrokReport {

    /// nil when the report states no usage: keep the last snapshot and retry.
    static func parse(_ payload: String, hostKey: String, now: Date = Date()) -> AgentUsageSnapshot? {
        let parts = payload.components(separatedBy: AgentUsageProbeCommand.grokAccountSeparator)
        guard let report = object(in: parts[0]), report["status"] as? String == "ok",
              let used = (report["usedPercent"] as? NSNumber)?.doubleValue, used.isFinite
        else { return nil }

        // Without an account the host stands in for one.
        let email = parts.dropFirst().first.flatMap(object(in:))
            .flatMap { ($0["userInfo"] as? [String: Any])?["email"] as? String }
            .flatMap { $0.isEmpty ? nil : $0 }
        let (kind, length) = window(report["period"] as? String)
        return AgentUsageSnapshot(
            provider: .grok,
            accountKey: "grok@\(email?.lowercased() ?? hostKey)",
            accountLabel: email,
            planLabel: (report["plan"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            windows: [AgentUsageWindow(
                kind: kind, usedPercent: max(0, used), resetsAt: date(report["resetsAt"]), windowLength: length)],
            fetchedAt: now)
    }

    private static func window(_ period: String?) -> (AgentUsageWindow.Kind, TimeInterval?) {
        let label = String(localized: "Usage", comment: "Agent usage window: the plan's only limit")
        switch period?.lowercased() {
        case "weekly": return (.weekly, AgentUsageWindowLength.weekly)
        case "monthly": return (.monthly(label), nil)
        default: return (.labelled(label), nil)
        }
    }

    /// The JSON object in `text`, without anything printed around it.
    private static func object(in text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return (try? JSONSerialization.boundedObject(with: Data(text[start...end].utf8))) as? [String: Any]
    }

    private static func date(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (fractional.date(from: string) ?? ISO8601DateFormatter().date(from: string))
            .flatMap(AgentUsageEpoch.sanitized)
    }
}
