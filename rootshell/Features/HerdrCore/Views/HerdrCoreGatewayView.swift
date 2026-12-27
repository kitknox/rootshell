// Copyright (c) 2026 Kit Knox / Rootshell LLC

import SwiftUI

/// Covers the gateway pane with the core's terminal list. Opening a row
/// attaches it as a tab; the program keeps running when the tab closes.
struct HerdrCoreGatewayView: View {
    let controller: HerdrCoreController

    @Setting(Settings.Theme.themedUI) private var themedUIEnabled
    @Environment(\.colorScheme) private var systemColorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 40
    /// The terminal and the core it belonged to when Kill was chosen.
    @State private var pendingKill: HerdrCore.Terminal?
    @State private var pendingKillCore: String?

    static let installCommand = "curl -fsSL https://releases.herdr.dev/core/install.sh | sh"

    var body: some View {
        let theme = themedUIEnabled
            ? HerdrTheme.resolve(tabID: controller.gateway?.containingTabID, windowID: controller.hostWindowId)
            : .none
        content(theme: theme)
            .transaction { $0.animation = nil }
            .background((theme.translucentBackground ?? theme.themeColors?.background ?? Color(uiColor: .systemBackground))
                .opacity(TransparencyManager.shared.terminalSurfaceOpacity))
            .environment(\.sheetThemeColors, theme.themeColors)
            .tint(theme.accentColor)
            .environment(\.colorScheme, theme.colorScheme ?? systemColorScheme)
            .confirmationDialog(
                pendingKill.map { String(localized: "Kill \($0.displayName)?") } ?? "",
                isPresented: Binding(get: { pendingKill != nil }, set: { if !$0 { pendingKill = nil } }),
                titleVisibility: .visible
            ) {
                Button("Kill Terminal", role: .destructive) {
                    if let terminal = pendingKill { controller.kill(terminal.address, core: pendingKillCore) }
                    pendingKill = nil
                }
                Button("Cancel", role: .cancel) { pendingKill = nil }
            } message: {
                Text("The program is hung up and ends. Detaching keeps it running instead.")
            }
            #if targetEnvironment(macCatalyst)
            .catalystCursorRegion()
            #endif
    }

    private func content(theme: ResolvedSheetTheme) -> some View {
        GeometryReader { geometry in
            let isCompact = geometry.size.width < 500
            ScrollView {
                VStack(spacing: isCompact ? 16 : 24) {
                    header
                    switch controller.phase {
                    case .missing:
                        installSection(theme: theme, headline: String(localized: "herdr-core is not installed on this host"))
                    case .needsUpdate(let message):
                        installSection(theme: theme, headline: message)
                    default:
                        terminalList(theme: theme)
                    }
                    if let error = controller.lastActionError {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    actions
                }
                .frame(maxWidth: 680)
                .padding(isCompact ? 16 : 32)
                .frame(maxWidth: .infinity)
                .frame(minHeight: geometry.size.height, alignment: .center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Image(systemName: "server.rack")
                .font(.system(size: iconSize))
                .foregroundStyle(.secondary)
            Text(controller.coreName ?? "herdr-core")
                .font(.title.weight(.semibold))
                .textSelection(.enabled)
            switch controller.phase {
            case .connecting:
                ProgressView("Connecting to herdr-core…")
            case .reconnecting(let reason):
                ProgressView("Reconnecting to herdr-core…")
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .connected:
                if let version = controller.coreVersion {
                    Text("herdr-core \(version)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            case .missing, .needsUpdate:
                EmptyView()
            }
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private func terminalList(theme: ResolvedSheetTheme) -> some View {
        let rows = controller.rows
        if controller.isActive, rows.isEmpty {
            VStack(spacing: 6) {
                Text("No terminals")
                    .font(.title3)
                Text("Start one here, or run `hc run --bg` on the host.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        } else if !rows.isEmpty {
            let terminals = Dictionary(firstWins: rows.map { ($0.id, $0.terminal) })
            let outline = controller.outline
            if outline.showsSpaceHeaders {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(outline.spaces) { space in
                        section(space.displayTitle, systemImage: "square.grid.2x2", newTerminalSource: space.addresses.first,
                                entries: space.tabs.flatMap(\.entries), terminals: terminals, theme: theme)
                    }
                    if !outline.loose.isEmpty {
                        section(String(localized: "Other Terminals"), systemImage: "terminal",
                                entries: outline.loose, terminals: terminals, theme: theme)
                    }
                }
            } else {
                card(entries: outline.spaces.flatMap { $0.tabs.flatMap(\.entries) } + outline.loose,
                     terminals: terminals, theme: theme)
            }
        }
    }

    private func section(
        _ title: String, systemImage: String, newTerminalSource: String? = nil, entries: [HerdrCoreOutline.Entry],
        terminals: [String: HerdrCore.Terminal], theme: ResolvedSheetTheme
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: systemImage)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let newTerminalSource {
                    HerdrCoreNewTerminalButton(controller: controller, source: newTerminalSource)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 4)
            card(entries: entries, terminals: terminals, theme: theme)
        }
    }

    private func card(
        entries: [HerdrCoreOutline.Entry], terminals: [String: HerdrCore.Terminal], theme: ResolvedSheetTheme
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(entries) { entry in
                if let terminal = terminals[entry.address] {
                    HerdrCoreTerminalRow(
                        terminal: terminal,
                        title: controller.title(of: terminal),
                        depth: entry.depth,
                        isOpen: controller.openAddresses.contains(entry.address),
                        open: { controller.open(entry.address) },
                        newTerminal: { controller.newTerminal(near: entry.address) },
                        kill: {
                            pendingKillCore = controller.coreID
                            pendingKill = terminal
                        },
                        setKeep: { controller.setKeep(entry.address, keep: $0) },
                        remove: { controller.remove(entry.address) }
                    )
                    if entry.id != entries.last?.id {
                        Divider().padding(.leading, 16)
                    }
                }
            }
        }
        .background(theme.themeColors?.rowBackground ?? Color.primary.opacity(0.035),
                    in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { actionButtons }
            VStack(spacing: 12) { actionButtons }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private var actionButtons: some View {
        if controller.isActive {
            if controller.templates.isEmpty {
                Button { controller.newTerminal() } label: {
                    Label("New Terminal", systemImage: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Menu {
                    Button("Shell", systemImage: "terminal") { controller.newTerminal() }
                        .showMenuItemIcons()
                    Section("Templates") {
                        ForEach(controller.templates) { template in
                            Button(template.name) { controller.runTemplate(template) }
                        }
                    }
                } label: {
                    Label("New Terminal", systemImage: "plus.rectangle.on.rectangle")
                } primaryAction: {
                    controller.newTerminal()
                }
                .buttonStyle(.borderedProminent)
            }
            Toggle(isOn: Binding(get: { controller.showFinished }, set: { controller.showFinished = $0 })) {
                Text("Show Finished")
            }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
        } else if controller.phase != .connecting {
            Button("Retry Connection") { controller.retryNow() }
                .buttonStyle(.bordered)
        }
        Button("Detach from herdr-core") { controller.detach() }
            .buttonStyle(.bordered)
    }

    private func installSection(theme: ResolvedSheetTheme, headline: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(headline)
                .font(.title3.weight(.semibold))
            Text("herdr-core keeps terminals and coding agents running on the host after you disconnect. Install it there, then retry.")
                .font(.callout)
                .foregroundStyle(.secondary)
            CopyableValueBlock(
                title: String(localized: "Install on the host"),
                value: Self.installCommand,
                font: .system(.callout, design: .monospaced)
            )
            if let gateway = controller.gateway {
                Button {
                    controller.detach()
                    gateway.sendUserInput(Data(Self.installCommand.utf8))
                } label: {
                    Label("Type into Gateway Shell", systemImage: "terminal")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.themeColors?.rowBackground ?? Color.primary.opacity(0.035),
                    in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct HerdrCoreTerminalRow: View {
    let terminal: HerdrCore.Terminal
    let title: String
    let depth: Int
    let isOpen: Bool
    let open: () -> Void
    let newTerminal: () -> Void
    let kill: () -> Void
    let setKeep: (Bool) -> Void
    let remove: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                HerdrCoreStatusIcon(terminal: terminal)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Text(terminal.address)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if terminal.keep == true {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Kept")
                }
                if isOpen {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.caption)
                        .foregroundStyle(.tint)
                        .accessibilityLabel("Open")
                }
            }
            .padding(.vertical, 10)
            .padding(.trailing, 16)
            .padding(.leading, 16 + CGFloat(min(depth, 6)) * 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!terminal.isLive)
        .contextMenuWithIcons {
            if terminal.isLive {
                Button(isOpen ? "Show" : "Open", systemImage: "rectangle.portrait.and.arrow.right", action: open)
                Button("New herdr-core Terminal", systemImage: "plus.rectangle.on.rectangle", action: newTerminal)
                Button(terminal.keep == true ? "Don’t Keep" : "Keep After Loss",
                       systemImage: terminal.keep == true ? "pin.slash" : "pin") {
                    setKeep(terminal.keep != true)
                }
                Button("Kill…", systemImage: "xmark.octagon", role: .destructive, action: kill)
            } else {
                Button("Remove", systemImage: "trash", role: .destructive, action: remove)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(terminal.isLive ? Text("Opens the terminal in a tab") : Text("Finished"))
    }

    private var subtitle: String {
        var parts: [String] = []
        if let message = terminal.status?.msg, !message.isEmpty {
            parts.append(message)
        } else if let program = terminal.programName, program != title {
            parts.append(program)
        }
        parts.append(Self.shortenPath(terminal.workingDirectory))
        if !terminal.isLive {
            parts.append(terminal.exit_code.map { String(localized: "exited \($0)") } ?? (terminal.reason ?? "finished"))
        } else if terminal.isAwaitingRestart {
            parts.append(String(localized: "waiting for a new shell"))
        }
        return parts.joined(separator: " · ")
    }

    private static func shortenPath(_ path: String) -> String {
        for root in ["/home/", "/Users/"] where path.hasPrefix(root) {
            let afterRoot = path.dropFirst(root.count)
            let username = afterRoot.prefix(while: { $0 != "/" })
            return "~" + afterRoot.dropFirst(username.count)
        }
        return path
    }
}

/// A terminal's OSC 7501 state, shared by the gateway list and the sidebar.
struct HerdrCoreStatusIcon: View {
    let terminal: HerdrCore.Terminal

    var body: some View {
        switch terminal.status?.state {
        case "working":
            ProgressView().controlSize(.small)
        case "blocked":
            Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(.orange)
        case "done":
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case "error":
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case "idle":
            Image(systemName: "circle").foregroundStyle(.secondary)
        default:
            Image(systemName: terminal.isLive ? "terminal" : "stop.circle")
                .foregroundStyle(.secondary)
        }
    }
}
