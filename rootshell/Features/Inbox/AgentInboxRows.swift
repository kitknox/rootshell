//
//  AgentInboxRows.swift
//  rootshell
//
//  Rows, group headers and the small marks the inbox draws.
//

import SwiftUI

struct AgentInboxGroupHeader: View {
    struct Action {
        let title: String
        var destructive = false
        let perform: () -> Void
    }

    let title: String
    let count: Int
    let action: Action?

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            Text(count.formatted()).monospacedDigit()
            Spacer()
            if let action {
                Button(action.title, action: action.perform)
                    .buttonStyle(.borderless)
                    .font(.footnote.weight(.semibold))
                    .themedForeground(action.destructive ? Color.red : Color.accentColor)
            }
        }
        .font(.footnote.weight(.semibold))
        .themedDetail()
        .textCase(nil)
    }
}

struct AgentInboxRowView: View {
    @Environment(\.themeLabels) private var labels
    let row: AgentInboxRow
    let now: Date
    /// The tab's number in the hosting window's strip, when the tab is still there.
    let tabNumber: Int?
    let isCurrentTab: Bool
    let highlighted: Bool
    let unreachable: Bool
    let resolving: Bool
    /// Nil while selecting, and for rows that only report progress.
    let onOpen: (() -> Void)?

    private var isUnread: Bool { !row.isRead && row.status != .other }

    var body: some View {
        if let onOpen {
            Button(action: onOpen) { content }
                .buttonStyle(.plain)
        } else {
            content
        }
    }

    private var content: some View {
        let highlight = highlighted ? Color.accentColor.opacity(0.10) : Color.clear
        let dot = labels?.adding(highlight).adjusted(.accentColor, minimum: 3) ?? .accentColor
        return HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(isUnread ? dot : Color.clear)
                .frame(width: 8, height: 8)
                .padding(.top, 8)
                .accessibilityHidden(true)
            AgentInboxGlyph(agent: row.agent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.summary ?? AgentInboxGlyph.displayName(for: row.agent))
                    .font(.subheadline.weight(isUnread ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                // Hooks fire on several hosts at once; two rows can
                // otherwise look identical.
                if row.host != nil || row.tab != nil || tabNumber != nil {
                    HStack(spacing: 5) {
                        if let tabNumber {
                            AgentInboxTabChip(number: tabNumber, isCurrent: isCurrentTab)
                        }
                        if let host = row.host {
                            AgentInboxHostChip(host: host)
                        }
                        if let tab = row.tab {
                            Text(tab)
                                .font(.caption2)
                                .themedDetail()
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 1)
                }

                if unreachable {
                    Text(String(localized: "This pane is no longer open.", comment: "Inbox row: its pane cannot be found"))
                        .font(.caption)
                        .themedForeground(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 6) {
                if resolving {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(AgentInboxTime.short(row.receivedAt, now: now))
                        .font(.caption2)
                        .themedDetail()
                }
                HStack(spacing: 4) {
                    AgentInboxStatusDot(status: row.status)
                    if let label = archivedStatusLabel {
                        Text(label)
                            .font(.caption2)
                            .themedDetail()
                            .lineLimit(1)
                    }
                }
            }
            .fixedSize()
        }
        .padding(.leading, 6)
        .padding(.trailing, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .themedSurface(highlight)
        .background(highlight)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isUnread ? String(localized: "Unread", comment: "Inbox row accessibility value") : "")
    }

    /// The archive keeps the status the event had when it was moved there.
    private var archivedStatusLabel: String? {
        guard row.isArchived else { return nil }
        switch row.status {
        case .blocked: return String(localized: "Needs You", comment: "Archived row status")
        case .failed: return String(localized: "Failed Runs", comment: "Archived row status")
        case .done: return String(localized: "Finished", comment: "Archived row status")
        case .other: return String(localized: "In Progress", comment: "Archived row status")
        }
    }
}

/// The agent's mark, drawn like the sidebar and tab bar draw it.
struct AgentInboxGlyph: View {
    let agent: String

    var body: some View {
        let id = AgentInboxAgentID.manifestID(for: agent)
        if AgentBrandMark.mark(for: id) != nil {
            AgentBrandMark(agentID: id, size: 18)
                .frame(width: 22, height: 22)
        } else {
            AgentBrandMark(mark: .symbol("terminal"), size: 16)
                .frame(width: 22, height: 22)
        }
    }

    /// Product names are proper nouns and are not localized.
    static func displayName(for agent: String) -> String {
        switch AgentInboxAgentID.manifestID(for: agent) {
        case "claude": "Claude"
        case "codex": "Codex"
        case "pi": "Pi"
        case "omp": "oh-my-pi"
        case "dsh": "DeepSeek"
        case "hermes": "Hermes"
        case "agy": "Antigravity"
        case "grok": "Grok"
        default: agent
        }
    }
}

struct AgentInboxStatusDot: View {
    let status: AgentInboxStatus
    @Environment(\.themeLabels) private var labels

    var body: some View {
        Group {
            if status == .done {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .black))
                    .themedForeground(.green, minimum: 3)
            } else {
                let ink = labels?.adjusted(color, minimum: 3) ?? color
                Circle()
                    .strokeBorder(ink, lineWidth: status == .other ? 1.5 : 0)
                    .background(Circle().fill(status == .other ? .clear : ink))
                    .frame(width: 11, height: 11)
            }
        }
        .frame(width: 15, height: 15)
    }

    private var color: Color {
        switch status {
        case .blocked: .orange
        case .done: .green
        case .failed: .red
        case .other: .green
        }
    }
}

/// Compact elapsed time; `Text(_, style: .relative)` reads like a stopwatch.
enum AgentInboxTime {
    static func short(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60:
            return String(localized: "Just Now", comment: "Inbox relative time")
        case ..<3600:
            return String(format: String(localized: "%lld min ago", comment: "Inbox relative time"), Int(seconds / 60))
        case ..<86_400:
            return String(format: String(localized: "%lld hr ago", comment: "Inbox relative time"), Int(seconds / 3600))
        default:
            return String(format: String(localized: "%lld d ago", comment: "Inbox relative time"), Int(seconds / 86_400))
        }
    }
}

/// The machine a message came from.
struct AgentInboxHostChip: View {
    let host: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fill = colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.05)
        HStack(spacing: 3) {
            Image(systemName: "server.rack")
                .font(.system(size: 8, weight: .semibold))
            Text(host)
                .font(.caption2.weight(.medium))
                .monospaced()
                .lineLimit(1)
        }
        .themedDetail()
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .themedSurface(fill)
        .background(Capsule().fill(fill))
        .accessibilityLabel(Text(String(localized: "Host", comment: "Inbox row host label") + " " + host))
    }
}

/// The tab's number as the tab strip and the Duo rail show it.
struct AgentInboxTabChip: View {
    let number: Int
    let isCurrent: Bool

    var body: some View {
        let fill = isCurrent ? Color.accentColor : Color.accentColor.opacity(0.22)
        Text(number.formatted())
            .font(.caption2.monospaced().weight(.bold))
            .themedForeground(isCurrent ? Color.white : Color.primary)
            .frame(minWidth: 16, minHeight: 15)
            .padding(.horizontal, 2)
            .themedSurface(fill)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(fill))
            .accessibilityLabel(isCurrent
                ? String(localized: "Tab \(number), current tab", comment: "Inbox row tab label")
                : String(localized: "Tab \(number)", comment: "Inbox row tab label"))
    }
}
