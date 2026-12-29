// Copyright (c) 2026 Kit Knox / Rootshell LLC

import SwiftUI

/// Covers the gateway pane with the core's terminal list. Opening a row
/// attaches it as a tab; the program keeps running when the tab closes.
struct HerdrCoreGatewayView: View {
    @Bindable var controller: HerdrCoreController
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let installCommand = "curl -fsSL https://releases.herdr.dev/core/install.sh | sh"

    var body: some View {
        GatewayLayout(controller: controller) { compact in
            connectionCard(compact: compact)
        } content: { accent in
            if controller.isActive {
                terminalList(accent: accent)
            } else if showsInstallCommand {
                GatewayGroup { installSection }
            } else if let error = controller.lastActionError {
                GatewayActionError(message: error) { controller.lastActionError = nil }
            }
        } options: {
            if controller.isActive {
                GatewayOptions {
                    Toggle("Show Finished", isOn: $controller.showFinished)
                }
            }
        }
        .herdrCoreTabDialogs(coordinator: controller.gatewayDialogs)
        .environment(\.gatewayPageID, controller.gatewayUUID)
    }

    private var showsInstallCommand: Bool {
        switch controller.phase {
        case .missing, .needsUpdate: true
        default: false
        }
    }

    private var status: (GatewayConnectionCard.Status, String?) {
        switch controller.phase {
        case .connecting: (.connecting, nil)
        case .connected: (.connected, nil)
        case .reconnecting(let reason): (.reconnecting, reason)
        case .needsUpdate(let reason): (.failed, reason)
        case .missing: (.failed, String(localized: "herdr-core is not installed on this host"))
        }
    }

    private func connectionCard(compact: Bool) -> some View {
        let (state, reason) = status
        return GatewayConnectionCard(
            controller: controller, status: state, metrics: metrics(compact: compact), reason: reason, compact: compact,
            disconnectMessage: Text("You’ll return to the shell. Terminals keep running on the server."),
            disconnect: { controller.detach() }
        )
    }

    private func metrics(compact: Bool) -> [ConnectionStatusCard.Spec] {
        guard controller.isActive else { return [] }
        let total = controller.outline.liveAddresses.count
        let open = controller.openAddresses.count
        var specs: [ConnectionStatusCard.Spec] = []
        if !compact, let since = controller.connectedSince { specs.append(.since(since)) }
        specs.append(.init(label: String(localized: "Open here"), value: String(localized: "\(open) of \(total)")))
        if !controller.outline.spaces.isEmpty {
            specs.append(.init(label: String(localized: "Spaces"), value: controller.outline.spaces.count.formatted()))
        }
        return specs
    }

    private func terminalList(accent: Color?) -> some View {
        let outline = controller.outline
        return VStack(alignment: .leading, spacing: 10) {
            GatewayListHeader(title: "Terminals") {
                newTerminalButton(accent: accent)
                Button("Refresh Terminals", systemImage: "arrow.clockwise") { controller.refreshGateway() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .help("Refresh spaces and templates")
            }
            if let error = controller.lastActionError {
                GatewayActionError(message: error) { controller.lastActionError = nil }
            }
            if controller.rows.isEmpty {
                GatewayGroup {
                    VStack(spacing: 8) {
                        Text("No terminals").font(.headline)
                        Text("Start a terminal to open a shell. It keeps running when you disconnect.")
                            .font(.subheadline)
                            .themedDetail()
                    }
                    .multilineTextAlignment(.center)
                    .padding(28)
                    .frame(maxWidth: .infinity)
                }
            } else if outline.showsSpaceHeaders {
                ForEach(outline.spaces) { space in
                    HStack {
                        Label(space.displayTitle, systemImage: "square.grid.2x2")
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        HerdrCoreNewTerminalButton(controller: controller, target: controller.launchTarget(in: space.id))
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityLabel("New terminal in \(space.displayTitle)")
                    }
                    .font(.subheadline.weight(.semibold))
                    card(space.tabs.flatMap(\.entries))
                }
                if !outline.loose.isEmpty {
                    Label("Other Terminals", systemImage: "terminal")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 8)
                    card(outline.loose)
                }
            } else {
                card(outline.spaces.first?.tabs.flatMap(\.entries) ?? outline.loose)
            }
            if controller.showsGatewayKeys {
                FlowLayout(spacing: 10) {
                    if controller.gatewaySelection != nil {
                        gatewayHint("↑ ↓", "Select")
                        gatewayHint("↩", "Open")
                        gatewayHint("T", "New Tab")
                        gatewayHint("X", "Kill…")
                    }
                    gatewayHint("N", "New Terminal")
                    gatewayHint("R", "Refresh")
                    gatewayHint("Esc", "Disconnect")
                }
                .padding(.top, 4)
            }
        }
    }

    private func card(_ entries: [HerdrCoreOutline.Entry]) -> some View {
        GatewayGroup {
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    if let terminal = controller.terminal(entry.address) {
                        HerdrCoreTerminalRow(controller: controller, terminal: terminal,
                                             title: controller.title(of: terminal), depth: entry.depth,
                                             isOpen: controller.openAddresses.contains(entry.address))
                            .gatewayRow(entry.address)
                        if entry.id != entries.last?.id {
                            Divider().padding(.leading, dynamicTypeSize.isAccessibilitySize ? 16 : 64)
                        }
                    }
                }
            }
        }
    }

    private func newTerminalButton(accent: Color?) -> some View {
        let darkInk = accent.map { ThemeContrast.prefersDarkInk(on: $0) } ?? false
        let label = Label("New Terminal", systemImage: "plus")
            .foregroundStyle(darkInk ? Color.black : .white)
            .padding(.vertical, 3)
        return Group {
            if controller.templates.isEmpty {
                Button { controller.newTerminal() } label: { label }
            } else {
                Menu {
                    Button("Shell", systemImage: "terminal") { controller.newTerminal() }
                        .showMenuItemIcons()
                    Section("Templates") {
                        ForEach(controller.templates) { template in
                            Button(template.name) { controller.runTemplate(template) }
                        }
                    }
                } label: { label } primaryAction: { controller.newTerminal() }
            }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }

    private var installSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if case .needsUpdate = controller.phase {
                Text("Update herdr-core on the host, then reconnect.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("herdr-core keeps terminals and coding agents running on the host after you disconnect. Install it there, then retry.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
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
    }
}

private struct HerdrCoreTerminalRow: View {
    let controller: HerdrCoreController
    let terminal: HerdrCore.Terminal
    let title: String
    let depth: Int
    let isOpen: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private func open() {
        controller.gatewayNavigatedByKey = false
        controller.gatewaySelection = terminal.address
        controller.open(terminal.address)
    }

    var body: some View {
        GatewayRow(name: "\(title) · \(terminal.address)", detail: Text(subtitle),
                   isOpen: isOpen, primaryTitle: isOpen ? "Show" : "Open",
                   open: open, canOpen: terminal.isLive,
                   selected: controller.showsGatewayKeys && controller.gatewaySelection == terminal.address,
                   indent: CGFloat(min(depth, 4)) * 12) {
            HerdrCoreStatusIcon(terminal: terminal)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    if terminal.keep == true {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .themedDetail()
                            .accessibilityLabel("Kept")
                    }
                }
                HStack(spacing: 5) {
                    if isOpen { Circle().fill(.green).frame(width: 6, height: 6) }
                    Text(terminal.address).monospaced().layoutPriority(1)
                    Text(subtitle).truncationMode(.middle)
                }
                .font(.caption)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .themedDetail()
            }
        } tabChoices: {
            EmptyView()
        } actions: {
            HerdrCoreTerminalMenu(controller: controller, terminal: terminal, dialogs: controller.gatewayDialogs, open: open)
        }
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

extension HerdrCoreController: ServerGateway {
    var gatewayRowIDs: [String] { outline.liveAddresses }

    func performGatewayAction(_ key: String) -> Bool {
        if key == "r" {
            refreshGateway()
            return true
        }
        guard isActive else { return false }
        if key == "n" {
            newTerminal()
            return true
        }
        guard let id = gatewaySelection, let terminal = terminal(id), terminal.isLive else { return false }
        switch key {
        case "return": open(id)
        case "t": newTerminal(target: launchTarget(near: id))
        case "x": gatewayDialogs.requestKill(terminal, target: identity(of: terminal), controller: self)
        default: return false
        }
        return true
    }
}
