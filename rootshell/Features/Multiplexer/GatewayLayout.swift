// Copyright (c) 2026 Kit Knox / Rootshell LLC

import SwiftUI

extension EnvironmentValues {
    /// A split alongside a pinned sidebar can be narrower than a phone.
    @Entry var narrowGateway = false
    /// The pane a status page is in, where a connection can show several.
    @Entry var gatewayPageID: UUID?
}

extension Binding where Value == Bool {
    /// Several windows can show a status page. Only the one the user acted in
    /// prompts, and only that one can take the prompt down.
    @MainActor
    func onPromptPage(_ pageID: UUID?, of gateway: any ServerGateway) -> Binding<Bool> {
        Binding(get: { wrappedValue && gateway.promptPageID == pageID },
                set: { if gateway.promptPageID == pageID { wrappedValue = $0 } })
    }
}

/// A gateway uses the tab's theme even when hosted outside the main SwiftUI tree.
struct GatewayLayout<Connection: View, Content: View, Options: View>: View {
    let controller: any ServerGateway
    @ViewBuilder let connection: (_ compact: Bool) -> Connection
    @ViewBuilder let content: (_ accent: Color?) -> Content
    @ViewBuilder let options: () -> Options

    @Setting(Settings.Theme.themedUI) private var themedUIEnabled
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var visibleRows = VisibleGatewayRows()

    var body: some View {
        ScrollViewReader { proxy in
            layout
                .environment(\.visibleGatewayRows, visibleRows)
                .onChange(of: KeyboardTracker.shared.isHardwareKeyboard) { _, _ in
                    controller.gatewayNavigatedByKey = false
                }
                .onChange(of: controller.gatewaySelection) { _, id in
                    if controller.showsGatewayKeys, let id, !visibleRows.ids.contains(id) {
                        proxy.scrollTo(id)
                    }
                }
                .onChange(of: controller.isPresentingGatewayDialog) { _, presented in
                    if presented {
                        if let pane = controller.page?.pane, pane.isFirstResponder { pane.resignFirstResponder() }
                    } else {
                        controller.restoreGatewayFocus()
                    }
                }
        }
    }

    private var layout: some View {
        let theme = themedUIEnabled
            ? HerdrTheme.resolve(tabID: controller.gatewayTabID, windowID: controller.hostWindowId)
            : .none
        return GeometryReader { geometry in
            let width = geometry.size.width
            let short = geometry.size.height < 540 && dynamicTypeSize <= .large
            let columns = controller.isActive && width >= 760 && dynamicTypeSize <= .xLarge
            let narrow = width < 320
            let inset: CGFloat = narrow ? 8 : (width < 500 ? 16 : 24)
            let minimumHeight = KeyboardTracker.shared.isSoftwareKeyboardVisible ? 0 : geometry.size.height
            ScrollView {
                if columns {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(spacing: 24) {
                            connection(short)
                            options()
                        }
                        .frame(width: min(360, width * 0.41))
                        content(theme.accentColor)
                    }
                    .frame(maxWidth: 1040)
                    .padding(.horizontal, inset)
                    .padding(.vertical, short ? 12 : 32)
                    .frame(maxWidth: .infinity, minHeight: minimumHeight)
                } else {
                    VStack(alignment: .leading, spacing: short ? 14 : 22) {
                        connection(short && width >= 340)
                        content(theme.accentColor)
                        options()
                    }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, inset)
                    .padding(.vertical, short ? 12 : inset)
                    .frame(maxWidth: .infinity, minHeight: minimumHeight)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .environment(\.narrowGateway, narrow)
        }
        .transaction { $0.animation = nil }
        .background((theme.translucentBackground ?? theme.themeColors?.background ?? Color(uiColor: .systemBackground))
            .opacity(TransparencyManager.shared.terminalSurfaceOpacity))
        .environment(\.sheetThemeColors, theme.themeColors)
        .environment(\.themeLabels, theme.themeColors?.labels)
        .themeTint(theme.accentColor)
        .environment(\.colorScheme, theme.colorScheme ?? systemColorScheme)
        #if targetEnvironment(macCatalyst)
        .catalystCursorRegion()
        #endif
    }
}

struct GatewayGroup<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.sheetThemeColors) private var colors
    @Environment(\.colorScheme) private var systemColorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return content
            .environment(\.themeLabels, colors?.rowLabels)
            .environment(\.colorScheme, colors?.rowLabels?.scheme ?? systemColorScheme)
            .themeTint(colors?.rowAccent)
            .background(colors?.rowBackground ?? Color.primary.opacity(0.045))
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
    }
}

struct GatewayActionError: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").themedForeground(.orange)
            Text(message)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark.circle.fill")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 12)
        .padding(.vertical, 6)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct GatewayListHeader<Actions: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let actions: Actions

    private var heading: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                heading
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                FlowLayout(spacing: 8) { actions }
            }
        }
        .font(.subheadline.weight(.semibold))
    }
}

/// A primary action, optional tab picker, and the same menu by touch or long press.
struct GatewayRow<Icon: View, Label: View, Choices: View, Actions: View>: View {
    let name: String
    let detail: Text
    let isOpen: Bool
    let primaryTitle: LocalizedStringKey
    let open: () -> Void
    var canOpen = true
    var selected = false
    var busy = false
    var indent: CGFloat = 0
    var hasPicker = false
    @ViewBuilder let icon: Icon
    @ViewBuilder let label: Label
    @ViewBuilder let tabChoices: Choices
    @ViewBuilder let actions: Actions
    @Environment(\.narrowGateway) private var narrow
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: narrow ? 0 : 12) {
                    if !narrow && !dynamicTypeSize.isAccessibilitySize {
                        icon
                            .font(.body.weight(.medium))
                            .foregroundStyle(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .frame(width: 36, height: 36)
                            .background {
                                let tile = RoundedRectangle(cornerRadius: 10, style: .continuous)
                                if isOpen {
                                    tile.fill(.tint.opacity(0.15))
                                } else {
                                    tile.fill(.primary.opacity(0.055))
                                }
                            }
                            .accessibilityHidden(true)
                    }
                    label
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if busy {
                        ProgressView().controlSize(.small)
                    } else if !narrow && !hasPicker && !dynamicTypeSize.isAccessibilitySize && canOpen {
                        actionLabel.layoutPriority(1)
                    }
                }
                .padding(.leading, narrow ? 10 + min(indent, 12) : 16 + indent)
                .padding(.trailing, 6)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canOpen)
            .accessibilityLabel(Text(name))
            .accessibilityValue(detail)
            .accessibilityHint(canOpen ? Text(primaryTitle) : Text(""))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenuWithIcons { actions }

            if hasPicker {
                MenuWithIcons {
                    tabChoices
                } label: {
                    actionLabel
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Show a tab in \(name)")
                .padding(.trailing, 6)
            }

            MenuWithIcons {
                actions
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("More for \(name)"))
            .padding(.trailing, 6)
        }
        .background {
            if selected { Rectangle().fill(.tint.opacity(0.12)) }
        }
        .overlay(alignment: .leading) {
            if selected { Capsule().fill(.tint).frame(width: 3).padding(.vertical, 12) }
        }
    }

    private var actionLabel: some View {
        HStack(spacing: 4) {
            Text(primaryTitle)
            if hasPicker {
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.tint)
        .padding(.horizontal, 12)
        .frame(minHeight: 32)
        .background(.tint.opacity(0.12), in: Capsule())
    }
}

struct GatewayOptions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Options")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            GatewayGroup {
                VStack(alignment: .leading, spacing: 14) { content }
                    .font(.body.weight(.medium))
                    .padding(16)
            }
        }
    }
}

struct GatewayConnectionCard: View {
    enum Status {
        case connecting, reconnecting, connected, failed
    }

    @Environment(\.narrowGateway) private var narrow
    @Environment(\.gatewayPageID) private var pageID
    let controller: any ServerGateway
    let status: Status
    let metrics: [ConnectionStatusCard.Spec]
    let reason: String?
    let compact: Bool
    let disconnectMessage: Text
    let disconnect: () -> Void

    private var state: (text: String, color: Color, busy: Bool) {
        switch status {
        case .connecting: (String(localized: "Connecting"), .orange, true)
        case .reconnecting: (String(localized: "Reconnecting"), .orange, true)
        case .connected: (String(localized: "Connected"), .green, false)
        case .failed: (String(localized: "Connection Failed"), .red, false)
        }
    }

    var body: some View {
        let title = controller.serverName
        GatewayGroup {
            ConnectionStatusCard(
                mark: .symbol(controller.gatewaySymbol),
                title: title,
                subtitle: [controller.kindLabel, controller.serverVersion].compactMap { $0 }.joined(separator: "\u{a0}· "),
                statusText: state.text,
                statusColor: state.color,
                isBusy: state.busy,
                isDisconnecting: false,
                connectedSince: controller.isActive ? controller.connectedSince : nil,
                specs: metrics,
                copyName: title,
                onDisconnect: { controller.confirmsDisconnect = true },
                message: reason,
                quickAction: reason == nil ? nil : .init(
                    title: controller.showsGatewayKeys ? String(localized: "Retry Connection (R)") : String(localized: "Retry Connection"),
                    symbol: "arrow.clockwise",
                    perform: { controller.retryNow() }
                ),
                compact: compact, narrow: narrow
            )
            .confirmationDialog(
                "Disconnect from \(title)?",
                isPresented: Binding(get: { controller.confirmsDisconnect }, set: { controller.confirmsDisconnect = $0 })
                    .onPromptPage(pageID, of: controller),
                titleVisibility: .visible
            ) {
                Button("Disconnect", role: .destructive, action: disconnect)
                Button("Cancel", role: .cancel) {}
            } message: {
                disconnectMessage
            }
        }
    }
}
