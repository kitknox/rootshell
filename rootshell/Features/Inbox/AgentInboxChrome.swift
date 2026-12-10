//
//  AgentInboxChrome.swift
//  rootshell
//
//  The inbox's controls: scope switch, search, filters, bulk actions, the
//  selection bar, the undo toast and the side-rail items.
//

import SwiftUI

/// Inbox or archive, each with its count.
struct AgentInboxScopeBar: View {
    @Binding var scope: AgentInboxPanelModel.Scope
    let inboxCount: Int
    let archiveCount: Int
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        HStack(spacing: 2) {
            item(.inbox, title: String(localized: "Inbox", comment: "Inbox scope"), count: inboxCount)
            item(.archive, title: String(localized: "Archive", comment: "Inbox scope"), count: archiveCount)
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(sheetThemeColors?.controlFill ?? (colorScheme == .dark ? Color.white.opacity(0.06) : Color(uiColor: .secondarySystemGroupedBackground)))
        )
    }

    private func item(_ value: AgentInboxPanelModel.Scope, title: String, count: Int) -> some View {
        let selected = value == scope
        return Button {
            withAnimation(.snappy(duration: 0.18)) { scope = value }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                if count > 0 {
                    Text(count.formatted())
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? selectedFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selectedFill: Color {
        sheetThemeColors?.selectedControlFill ?? (colorScheme == .dark ? Color.white.opacity(0.14) : Color(uiColor: .systemBackground))
    }
}

struct AgentInboxSearchField: View {
    @Binding var text: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField(String(localized: "Search", comment: "Inbox search placeholder"), text: $text)
                .font(.subheadline)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(String(localized: "Clear Search", comment: "Inbox search clear button"))
            }
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 34)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(sheetThemeColors?.controlFill ?? (colorScheme == .dark ? Color.white.opacity(0.06) : Color(uiColor: .secondarySystemGroupedBackground)))
        )
    }
}

struct AgentInboxFilterMenu: View {
    @Bindable var model: AgentInboxPanelModel
    let offersTabFilter: Bool
    var touchSized = false

    var body: some View {
        Menu {
            Picker(String(localized: "Status", comment: "Inbox filter section"), selection: $model.statusFilter) {
                ForEach(AgentInboxPanelModel.StatusFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.inline)
            Section {
                if model.scope == .inbox {
                    Toggle(String(localized: "Unread Only", comment: "Inbox filter"), isOn: $model.unreadOnly)
                }
                if offersTabFilter {
                    Toggle(String(localized: "This Tab Only", comment: "Inbox filter"), isOn: $model.currentTabOnly)
                }
            }
            Picker(String(localized: "Group By", comment: "Inbox grouping menu"), selection: $model.grouping) {
                ForEach(AgentInboxPanelModel.Grouping.allCases) { grouping in
                    Text(grouping.title).tag(grouping)
                }
            }
            .pickerStyle(.menu)
        } label: {
            Label(String(localized: "Filter", comment: "Inbox filter menu"),
                  systemImage: model.filtersActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .labelStyle(.iconOnly)
                .font(.title3)
                .panelTouchTarget(touchSized, minWidth: 36, minHeight: 36)
        }
        .menuActionDismissBehavior(.disabled)
        .accessibilityValue(model.filtersActive ? String(localized: "Filtered", comment: "Inbox filter menu state") : "")
    }
}

/// Bulk actions on the whole inbox, plus the presentation picker where the
/// menu stands in for the header (a side rail).
struct AgentInboxMoreMenu: View {
    let model: AgentInboxPanelModel
    var touchSized = false
    var presentation: PanelPresentation?
    var onSwitchPresentation: ((PanelPresentation) -> Void)?

    var body: some View {
        let store = AgentInboxStore.shared
        let unread = store.rows.contains { !$0.isRead && !$0.isArchived && $0.status != .other }
        let archivable = store.rows.filter(\.canArchive)
        Menu {
            Section {
                Button {
                    store.markAllRead()
                } label: {
                    Label(String(localized: "Mark All as Read", comment: "Inbox bulk action"), systemImage: "envelope.open")
                }
                .disabled(!unread)
                Button {
                    model.archiveRead(in: store)
                } label: {
                    Label(String(localized: "Archive Read Messages", comment: "Inbox bulk action"), systemImage: "archivebox")
                }
                .disabled(!archivable.contains(where: \.isRead))
                Button {
                    model.archiveAll(in: store)
                } label: {
                    Label(String(localized: "Archive All Messages", comment: "Inbox bulk action"), systemImage: "archivebox.fill")
                }
                .disabled(archivable.isEmpty)
            }
            Section {
                Button(role: .destructive) {
                    model.scope = .archive
                    model.clearArchive(in: store)
                } label: {
                    Label(String(localized: "Clear Archive", comment: "Inbox bulk action"), systemImage: "trash")
                }
                .disabled(!store.rows.contains(where: \.isArchived))
            }
            if let presentation, let onSwitchPresentation {
                Picker(String(localized: "Show As", comment: "Panel presentation menu section title"),
                       selection: Binding(get: { presentation }, set: { onSwitchPresentation($0) })) {
                    ForEach(PanelPresentation.allCases, id: \.self) { item in
                        Label(item.title, systemImage: item.systemImage).tag(item)
                    }
                }
                .pickerStyle(.menu)
            }
        } label: {
            // Titled, so a side rail's overflow can name it.
            Label(String(localized: "Inbox Actions", comment: "Inbox bulk actions menu"), systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .panelTouchTarget(touchSized)
        }
    }
}

/// Actions on the selected rows, at the foot of the list while selecting.
struct AgentInboxSelectionBar: View {
    @Bindable var model: AgentInboxPanelModel
    /// Rows the filters leave on screen; "Select All" takes only these.
    let visibleIDs: [String]
    let fill: AnyShapeStyle
    var touchSized = false

    var body: some View {
        let store = AgentInboxStore.shared
        let selected = store.rows(ids: model.selection)
        let allSelected = !visibleIDs.isEmpty && Set(visibleIDs).isSubset(of: model.selection)
        let anyUnread = selected.isEmpty || selected.contains { !$0.isRead }
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: touchSized ? 4 : 12) {
                Button(allSelected
                       ? String(localized: "Deselect All", comment: "Inbox selection action")
                       : String(localized: "Select All", comment: "Inbox selection action")) {
                    model.selection = allSelected ? [] : Set(visibleIDs)
                }
                .disabled(visibleIDs.isEmpty)
                Spacer(minLength: 4)
                ViewThatFits(in: .horizontal) {
                    actions(store: store, selected: selected, anyUnread: anyUnread, titled: true)
                    actions(store: store, selected: selected, anyUnread: anyUnread, titled: false)
                }
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .frame(minHeight: touchSized ? 46 : 36)
        }
        .background(fill)
    }

    private func actions(store: AgentInboxStore, selected: [AgentInboxRow], anyUnread: Bool, titled: Bool) -> some View {
        HStack(spacing: touchSized ? 6 : 14) {
            action(anyUnread
                   ? String(localized: "Mark as Read", comment: "Inbox selection action")
                   : String(localized: "Mark as Unread", comment: "Inbox selection action"),
                   systemImage: anyUnread ? "envelope.open" : "envelope.badge", titled: titled) {
                model.toggleRead(model.selection, in: store)
            }
            .disabled(selected.isEmpty)
            if model.scope == .archive {
                action(String(localized: "Move to Inbox", comment: "Inbox selection action"),
                       systemImage: "tray.and.arrow.up", titled: titled) {
                    model.unarchive(model.selection, in: store)
                }
                .disabled(selected.isEmpty)
            } else {
                action(String(localized: "Archive", comment: "Inbox selection action"),
                       systemImage: "archivebox", titled: titled) {
                    model.archive(model.selection, in: store)
                }
                .disabled(!selected.contains(where: \.canArchive))
            }
            action(String(localized: "Delete", comment: "Inbox selection action"),
                   systemImage: "trash", titled: titled, role: .destructive) {
                model.delete(model.selection, in: store)
            }
            .disabled(selected.isEmpty)
        }
        .fixedSize()
    }

    private func action(_ title: String, systemImage: String, titled: Bool, role: ButtonRole? = nil,
                        perform: @escaping () -> Void) -> some View {
        Button(role: role, action: perform) {
            if titled {
                Label(title, systemImage: systemImage).labelStyle(.titleAndIcon)
            } else {
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
                    .panelTouchTarget(touchSized, minWidth: 40)
            }
        }
        .accessibilityLabel(title)
    }
}

struct AgentInboxUndoToast: View {
    let undo: AgentInboxPanelModel.Undo
    let fill: AnyShapeStyle
    let stroke: Color
    let onUndo: () -> Void
    let onExpire: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(undo.message)
                .font(.subheadline)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(action: onUndo) {
                Text(String(localized: "Undo", comment: "Inbox undo toast button"))
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(fill))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(stroke))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .task(id: undo.id) {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            onExpire()
        }
    }
}

#if !targetEnvironment(macCatalyst) && !os(visionOS)
/// The open panel's actions as side-rail items, for the window's rail or a sheet's own.
@available(iOS 27.1, *)
struct AgentInboxRailItems: ToolbarContent {
    let model: AgentInboxPanelModel
    var presentation: PanelPresentation?
    var onSwitchPresentation: ((PanelPresentation) -> Void)?
    let onClose: () -> Void

    var body: some ToolbarContent {
        // A gap sets the panel's items apart from the window's own.
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: onClose) {
                Label(String(localized: "Close Agent Inbox", comment: "Agent inbox close button"), systemImage: "xmark")
            }
            .labelStyle(.iconOnly)
        }
        .visibilityPriority(.high)
        ToolbarItem(placement: .topBarTrailing) {
            AgentInboxMoreMenu(model: model, presentation: presentation, onSwitchPresentation: onSwitchPresentation)
        }
        .visibilityPriority(.high)
    }
}

/// Opens the inbox from the window's rail while unread messages wait.
@available(iOS 27.1, *)
struct AgentInboxRailOpenItem: ToolbarContent {
    let unread: Int
    let onOpen: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: onOpen) {
                Label(String(localized: "Agent Inbox", comment: "Rail button that opens the agent inbox"), systemImage: "tray.full")
            }
            .labelStyle(.iconOnly)
            .badge(unread)
            .accessibilityValue(String(localized: "\(unread) unread", comment: "Inbox unread count"))
        }
        // The tab button keeps its slot; this one moves into "…" first.
        .visibilityPriority(.low)
    }
}
#endif

/// The phone sheet's own rail, inside `PanelSheetNavigation`.
struct AgentInboxSheetRail: ViewModifier {
    let active: Bool
    let model: AgentInboxPanelModel
    let onClose: () -> Void

    func body(content: Content) -> some View {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        if #available(iOS 27.1, *) {
            content.panelSheetRail(active) {
                AgentInboxRailItems(model: model, onClose: onClose)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
