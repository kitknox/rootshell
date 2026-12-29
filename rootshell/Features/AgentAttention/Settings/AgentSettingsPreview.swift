//
//  AgentSettingsPreview.swift
//  rootshell
//
//  The preview above Settings → Coding Agents: a terminal beside the tab
//  sidebar, built from the app's own rows and image card with sample data,
//  so each switch shows what it really changes.
//

import SwiftUI
import UIKit

struct AgentSettingsPreview: View {
    @Setting(Settings.CodingAgents.detectionEnabled) private var detection
    @Setting(Settings.CodingAgents.attentionBadges) private var badges
    @Setting(Settings.CodingAgents.projectProbes) private var projects
    @Setting(Settings.CodingAgents.usageTracking) private var usage
    @Setting(Settings.CodingAgents.imagePreviews) private var images
    @Setting(Settings.Sidebar.agentRowStyle) private var rowStyle

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sheetThemeColors) private var theme
    @Environment(\.self) private var environment
    @State private var beat = AgentPreviewBeat.asking
    @State private var isVisible = false
    @State private var start = Date()

    private var accent: Color { theme?.accentColor ?? .accentColor }

    private var metrics: SidebarMetrics {
        SidebarMetrics(textSize: 12, density: .compact).withAgentRowStyle(rowStyle)
    }

    private var plays: Bool { isVisible && scenePhase == .active && !reduceMotion }

    var body: some View {
        PreviewSceneCard(values: .zero, height: 256) { context, kit, _ in kit.stage(&context) }
            .overlay {
                window
                    .frame(maxWidth: 560)
                    .padding(EdgeInsets(top: 11, leading: 11, bottom: 15, trailing: 11))
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.4),
                   value: [detection, badges, projects, usage, images])
            .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: rowStyle)
            // A picture of the app, so its text keeps its size.
            .dynamicTypeSize(.large)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .task(id: plays) {
                guard plays else { return }
                while true {
                    do { try await Task.sleep(for: .seconds(3.2)) } catch { return }
                    withAnimation(.smooth(duration: 0.35)) { beat = beat.next }
                }
            }
    }

    // MARK: Window

    private var window: some View {
        let palette = WindowPreviewPalette.current(sheetThemeColors: theme, environment: environment)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return GeometryReader { proxy in
            let sidebarWidth = min(max(proxy.size.width * 0.68, 224), 280)
            ZStack(alignment: .topLeading) {
                palette.background.color()
                AgentPreviewTerminal(beat: beat, palette: palette)
                    .padding(.leading, sidebarWidth + 13)
                    .padding([.bottom, .trailing], 9)
                sidebar
                    .frame(width: sidebarWidth)
                    .padding(6)
                if images && detection {
                    PaneImageStackView(
                        content: .image(AgentPreviewImages.all[beat.imageIndex], id: AgentPreviewImages.ids[beat.imageIndex],
                                        name: "", count: beat.imageIndex + 1),
                        side: 62, onOpen: {}, onDismiss: {}, onHover: { _ in }
                    )
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.7, anchor: .topTrailing).combined(with: .opacity))
                }
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(palette.isLight ? 0.5 : 0.12), lineWidth: 0.75) }
        .shadow(color: .black.opacity(palette.isLight ? 0.18 : 0.35), radius: 9, y: 5)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return VStack(spacing: 0) {
            VStack(spacing: metrics.rowSpacing) {
                row("Fix login bug", agent: beat.claude(since: start), project: ("storefront", "fix/login"), isSelected: true)
                row("Add export tests", agent: beat.codex(since: start), project: ("api", "main"))
                row("~/notes")
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
            Spacer(minLength: 0)
            if usage && detection {
                VStack(spacing: 2) {
                    Divider()
                        .padding(.bottom, 3)
                    ForEach(AgentPreviewUsage.rows, id: \.id) { row in
                        UsageCompactRow(row: row, metrics: metrics, colors: UsageColors(labels: theme?.labels, accent: accent))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxHeight: .infinity)
        .background(theme?.background ?? Color(uiColor: .systemBackground))
        .environment(\.themeLabels, theme?.labels)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }

    private func row(_ title: String, agent: AgentRowState? = nil, project: (name: String, branch: String)? = nil,
                     isSelected: Bool = false) -> some View {
        SidebarTabRow(
            title: title,
            agentRow: detection && badges ? agent : nil,
            contextLine: projects ? project.map {
                AgentProjectIdentity(hostKey: nil, path: "/\($0.name)", label: $0.name, branch: $0.branch, source: .probe)
            } : nil,
            isSelected: isSelected,
            shortcutHint: nil,
            metrics: metrics,
            accentTint: accent,
            showsCloseButton: false,
            onClose: {}
        )
    }
}

// MARK: - Sample data

/// The story the preview repeats: one agent stops to ask while another finishes.
private enum AgentPreviewBeat: Int, CaseIterable {
    case editing, asking, testing, reviewing

    var next: Self { Self(rawValue: rawValue + 1) ?? .editing }

    var imageIndex: Int { min(rawValue, AgentPreviewImages.all.count - 1) }

    func claude(since start: Date) -> AgentRowState {
        AgentRowState(status: self == .asking ? .blocked : .working, agentID: "claude", agentDisplayName: "Claude Code",
                      workingSince: start.addingTimeInterval(-42))
    }

    func codex(since start: Date) -> AgentRowState {
        let isDone = self == .testing || self == .reviewing
        return AgentRowState(status: isDone ? .done : .working, agentID: "codex", agentDisplayName: "Codex",
                             workingSince: isDone ? nil : start.addingTimeInterval(-190),
                             finishedAt: isDone ? start : nil, unread: isDone)
    }
}

private enum AgentPreviewUsage {
    static let rows = [
        row(.claude, .claude, session: 42, weekly: 18),
        row(.codex, .codex, session: 76, weekly: 35),
    ]

    private static func row(_ provider: AgentUsageProvider, _ brand: AgentUsageBrand,
                            session: Double, weekly: Double) -> AgentUsageCenter.Row {
        AgentUsageCenter.Row(
            provider: provider, brand: brand,
            content: .usage(AgentUsageSnapshot(
                provider: provider, accountKey: "sample",
                windows: [AgentUsageWindow(kind: .session, usedPercent: session),
                          AgentUsageWindow(kind: .weekly, usedPercent: weekly)],
                fetchedAt: .now)),
            isStale: false, otherAccountCount: 0)
    }
}

/// Screenshots of the page the sample agent is working on.
private enum AgentPreviewImages {
    static let ids = all.map { _ in UUID() }
    static let all = [
        page(top: UIColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 1), bottom: UIColor(red: 0.62, green: 0.36, blue: 0.92, alpha: 1)),
        page(top: UIColor(red: 0.10, green: 0.62, blue: 0.62, alpha: 1), bottom: UIColor(red: 0.16, green: 0.40, blue: 0.80, alpha: 1)),
        page(top: UIColor(red: 0.98, green: 0.58, blue: 0.36, alpha: 1), bottom: UIColor(red: 0.90, green: 0.32, blue: 0.52, alpha: 1)),
    ]

    /// A sign-in card on a gradient.
    private static func page(top: UIColor, bottom: UIColor) -> UIImage {
        let side: CGFloat = 80
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { renderer in
            let context = renderer.cgContext
            if let gradient = CGGradient(colorsSpace: nil, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: nil) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            }
            func fill(_ rect: CGRect, radius: CGFloat, _ color: UIColor) {
                color.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
            }
            fill(CGRect(x: 17, y: 15, width: 46, height: 50), radius: 6, .white)
            fill(CGRect(x: 34, y: 20, width: 12, height: 12), radius: 6, top)
            fill(CGRect(x: 23, y: 37, width: 34, height: 6), radius: 2, UIColor(white: 0.9, alpha: 1))
            fill(CGRect(x: 23, y: 46, width: 34, height: 6), radius: 2, UIColor(white: 0.9, alpha: 1))
            fill(CGRect(x: 23, y: 55, width: 34, height: 6), radius: 3, bottom)
        }
    }
}

// MARK: - Terminal

/// The selected agent's screen, in the terminal theme's colors.
private struct AgentPreviewTerminal: View {
    let beat: AgentPreviewBeat
    let palette: WindowPreviewPalette

    private var lines: [(text: String, color: PreviewRGB)] {
        let p = palette
        let transcript: [(String, PreviewRGB)] = [
            ("> fix redirect", p.dim),
            ("", p.dim),
            ("● Read session.ts", p.foreground),
            ("  118 lines", p.dim),
            ("● Read redirect.ts", p.foreground),
            ("  64 lines", p.dim),
            ("● Edit redirect.ts", p.foreground),
            ("  - return \"/\"", p.red),
            ("  + return next", p.green),
            ("", p.dim),
        ]
        switch beat {
        case .editing:
            return transcript + [("* Editing…", p.accent)]
        case .asking:
            return transcript + [("Make this edit?", p.yellow), ("> 1. Yes", p.blue), ("  2. No", p.foreground)]
        case .testing:
            return transcript + [("● Run npm test", p.foreground), ("", p.dim), ("* Testing…", p.accent)]
        case .reviewing:
            return transcript + [("● Run npm test", p.foreground), ("  42 passed", p.green), ("", p.dim), ("* Reviewing…", p.accent)]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line.text.isEmpty ? " " : line.text)
                    .foregroundStyle(line.color.color())
            }
        }
        .font(.system(size: 8, design: .monospaced))
        .lineLimit(1)
        .fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .id(beat)
        .transition(.opacity)
    }
}

// MARK: - Sample notification

/// The banner the chosen policy would send, stepping through the events it allows.
struct AgentNotificationSample: View {
    let policy: AgentNotificationPolicy

    @Setting(Settings.Notifications.agentIncludePrompt) private var includesQuestion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var index = 0

    private var statuses: [AgentAttentionStatus] {
        [.blocked, .done, .failed, .working].filter(policy.allows)
    }

    private var status: AgentAttentionStatus? {
        statuses.isEmpty ? nil : statuses[index % statuses.count]
    }

    var body: some View {
        PreviewSceneCard(values: .zero, height: 132) { context, kit, _ in kit.stage(&context) }
            .overlay {
                ZStack {
                    if let status {
                        banner(content(for: status))
                            .id(status)
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    } else {
                        Label("No agent notifications", systemImage: "bell.slash")
                            .font(.subheadline)
                            .themedDetail()
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .animation(.smooth(duration: 0.4), value: status)
            .animation(.smooth(duration: 0.25), value: includesQuestion)
            .accessibilityHidden(true)
            .onChange(of: policy) { index = 0 }
            .task(id: "\(policy.rawValue) \(scenePhase == .active)") {
                guard scenePhase == .active, statuses.count > 1 else { return }
                while true {
                    do { try await Task.sleep(for: .seconds(3.5)) } catch { return }
                    index += 1
                }
            }
    }

    private func content(for status: AgentAttentionStatus) -> AgentNotificationContent {
        .make(AgentNotificationContent.Context(
            status: status,
            agentName: "Claude Code",
            projectLabel: "storefront",
            projectBranch: "fix/login",
            tabTitle: "Fix login bug",
            workingSince: status == .working ? Date(timeIntervalSinceNow: -42) : nil,
            lastDuration: 252,
            promptSummary: includesQuestion ? String(localized: "Do you want to make this edit to redirect.ts?",
                                                     comment: "Sample agent question in a notification preview") : nil))
    }

    private func banner(_ content: AgentNotificationContent) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(AppIconManager.shared.selectedVariant.previewAssetName)
                .resizable()
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: content.title)
                        .fontWeight(.semibold)
                    Spacer(minLength: 8)
                    Text("now", comment: "Notification preview: time of arrival")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: content.subtitle)
                    .fontWeight(.medium)
                Text(verbatim: content.body)
                    .contentTransition(.opacity)
            }
            .font(.footnote)
            .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        .environment(\.themeLabels, nil)
    }
}
