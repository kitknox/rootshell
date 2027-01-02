//
//  SwipeGesturesSettingsView.swift
//  rootshell
//
//  Lets users customize what the terminal's left and right horizontal swipes do.
//  Bindings are stored in SwipeGestureManager and apply to both iOS direct-touch
//  swipes and Mac Catalyst trackpad horizontal pan swipes.
//

import SwiftUI

struct SwipeGesturesSettingsView: View {
    #if os(visionOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    @State private var manager = SwipeGestureManager.shared
    @State private var toolbarManager = KeyboardToolbarManager.shared
    @State private var showingResetConfirmation = false
    @State private var swapTrigger = 0
    @State private var editing: AreaSwipe?

    private struct AreaSwipe: Hashable {
        let area: TerminalSwipeArea
        let direction: SwipeDirection
    }
    #if !targetEnvironment(macCatalyst)
    @Setting(Settings.Gestures.scrollMode) private var scrollModeEnabled
    #endif

    // Built-in pair presets shown in the Quick Setup section. Tapping a row
    // applies both directions in one batch update.
    private struct QuickSetupPair: Identifiable {
        let id: String
        let title: String
        let icon: String
        let left: SwipeGestureBinding
        let right: SwipeGestureBinding
    }

    private static let quickSetupPairs: [QuickSetupPair] = [
        .init(
            id: "none",
            title: String(localized: "None", comment: "Quick setup pair: disable both swipes"),
            icon: "nosign",
            left: .preset(.none),
            right: .preset(.none)
        ),
        .init(
            id: "appTabs",
            title: String(localized: "App Tabs", comment: "Quick setup pair: switch app tabs"),
            icon: "square.on.square",
            left: .preset(.nextTab),
            right: .preset(.previousTab)
        ),
        .init(
            id: "panes",
            title: String(localized: "Panes", comment: "Quick setup pair: move the focus between split panes"),
            icon: "rectangle.split.2x1",
            left: .preset(.nextPane),
            right: .preset(.previousPane)
        ),
        .init(
            id: "tmuxWindows",
            title: String(localized: "Tmux Windows", comment: "Quick setup pair: switch tmux windows"),
            icon: "rectangle.stack",
            left: .preset(.tmuxNextWindow),
            right: .preset(.tmuxPreviousWindow)
        ),
        .init(
            id: "tmuxSessions",
            title: String(localized: "Tmux Sessions", comment: "Quick setup pair: switch tmux sessions"),
            icon: "macwindow.on.rectangle",
            left: .preset(.tmuxNextSession),
            right: .preset(.tmuxPreviousSession)
        ),
        .init(
            id: "zellijTabs",
            title: String(localized: "Zellij Tabs", comment: "Quick setup pair: switch zellij tabs"),
            icon: "rectangle.split.3x1",
            left: .preset(.zellijNextTab),
            right: .preset(.zellijPreviousTab)
        ),
    ]

    var body: some View {
        List {
            #if !targetEnvironment(macCatalyst)
            if shouldShowScrollModeWarning {
                Section {
                    scrollModeWarningRow
                }
            }
            #endif
            if manager.grid.areas.isEmpty {
                quickSetupSection
                directionsSection
            }
            #if targetEnvironment(macCatalyst)
            if !manager.grid.areas.isEmpty {
                directionsSection
            }
            #endif
            Section {
                countPicker("Rows", selection: $manager.grid.rows)
                countPicker("Columns", selection: $manager.grid.columns)
                if !manager.grid.areas.isEmpty {
                    areaGrid
                    Toggle("Show Areas While Swiping", isOn: $manager.showsAreas)
                        .themedRow()
                    if manager.showsAreas {
                        Toggle("Show All Areas", isOn: $manager.showsAllAreas)
                            .themedRow()
                    }
                }
            } header: {
                Text("Swipe Areas")
            } footer: {
                Text("Divides the tab evenly, whichever panes are in it. Swipes act by the area they start in. Tap an action to change it or the area’s color. Trackpad swipes always use the shared actions.")
            }
            captureModeNoteSection
            if manager.isCustomized {
                resetSection
            }
        }
        .themedList()
        .navigationTitle("Swipe Gestures")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            #if os(visionOS)
            ToolbarItem(placement: .cancellationAction) {
                PanelBarButton.close("Done") { dismiss() }
            }
            #endif
            SettingsScreenPinMenu(groups: [.gestures])
        }
        .navigationDestination(item: $editing) { swipe in
            SwipeBindingPickerView(
                direction: swipe.direction,
                current: manager.binding(for: swipe.direction, area: swipe.area),
                onSelect: { manager.setBinding($0, for: swipe.direction, area: swipe.area) },
                areaColor: Binding(
                    get: { manager.color(for: swipe.area) },
                    set: { manager.setColor($0, for: swipe.area) }
                )
            )
            .settingsCloseItem()
        }
        .confirmationDialog("Reset to Defaults?", isPresented: $showingResetConfirmation) {
            Button("Reset", role: .destructive) {
                manager.resetToDefaults()
            }
        } message: {
            Text("Restore left swipe to Next Tab and right swipe to Previous Tab everywhere, and use a single swipe area.")
        }
    }

    // MARK: - Sections

    private func countPicker(_ title: LocalizedStringKey, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(TerminalSwipeGrid.limits, id: \.self) { Text($0, format: .number) }
        }
        .themedRow()
    }

    /// The tab in miniature, each area showing its actions.
    private var areaGrid: some View {
        Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(0..<manager.grid.rows, id: \.self) { row in
                GridRow {
                    ForEach(0..<manager.grid.columns, id: \.self) { column in
                        areaCell(TerminalSwipeArea(grid: manager.grid, row: row, column: column))
                    }
                }
            }
        }
        // The same sides as on screen, in every language.
        .environment(\.layoutDirection, .leftToRight)
        .padding(.vertical, 4)
        .themedRow()
        .settingContextMenu(Settings.Gestures.swipeBindings)
    }

    private func areaCell(_ area: TerminalSwipeArea) -> some View {
        let color = manager.color(for: area)
        return VStack(spacing: 0) {
            areaButton(.left, area: area)
            Divider()
            areaButton(.right, area: area)
        }
        .background(color.opacity(0.2), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.6))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Row \(area.row + 1), Column \(area.column + 1)"))
    }

    private func areaButton(_ direction: SwipeDirection, area: TerminalSwipeArea) -> some View {
        let binding = manager.binding(for: direction, area: area)
        return Button {
            editing = AreaSwipe(area: area, direction: direction)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: direction == .left ? "arrow.left" : "arrow.right")
                    .foregroundStyle(.secondary)
                Text(binding.displaySummary)
                    .foregroundStyle(binding.isDisabled ? .secondary : .primary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        // Plain, so the list row does not press every button at once.
        .buttonStyle(.plain)
        .accessibilityLabel(Text(direction == .left ? "Left Swipe" : "Right Swipe"))
        .accessibilityValue(Text(binding.displaySummary))
    }

    private var quickSetupSection: some View {
        Section {
            ForEach(Self.quickSetupPairs) { pair in
                quickSetupRow(pair)
            }
        } header: {
            Text("Quick Setup")
        } footer: {
            if !matchedAnyPair {
                Text("Custom configuration — use Customize Directions below.")
            }
        }
    }

    private func quickSetupRow(_ pair: QuickSetupPair) -> some View {
        Button {
            manager.setBindings(left: pair.left, right: pair.right)
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(systemName: pair.icon)
                Text(pair.title)
                    .foregroundStyle(.primary)
                Spacer()
                if matchesPair(pair) {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
        .themedRow()
    }

    private func matchesPair(_ pair: QuickSetupPair) -> Bool {
        manager.leftBinding == pair.left && manager.rightBinding == pair.right
    }

    private var matchedAnyPair: Bool {
        Self.quickSetupPairs.contains { matchesPair($0) }
    }

    #if !targetEnvironment(macCatalyst)
    private var shouldShowScrollModeWarning: Bool {
        !scrollModeEnabled
            && manager.activeTouchBindings.contains { !$0.isDisabled }
    }

    private var scrollModeWarningRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.title3)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Scroll Mode is off")
                        .foregroundStyle(.primary)
                    SettingPinTag(Settings.Gestures.scrollMode.erased)
                }
                Text("Single-finger horizontal swipes need Scroll Mode to fire.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: $scrollModeEnabled)
                .labelsHidden()
        }
        .themedRow()
        .settingContextMenu(Settings.Gestures.scrollMode)
    }
    #endif

    private var directionsSection: some View {
        Section {
            directionRow(.left)
            directionRow(.right)
        } header: {
            HStack {
                Text("Customize Directions")
                Spacer()
                Button {
                    swapTrigger &+= 1
                    manager.swapBindings()
                } label: {
                    Label(
                        String(localized: "Swap", comment: "Button to swap left and right swipe bindings"),
                        systemImage: "arrow.left.arrow.right"
                    )
                    .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .disabled(manager.leftBinding == manager.rightBinding)
                .accessibilityLabel(Text("Swap left and right swipe bindings"))
                .sensoryFeedback(.success, trigger: swapTrigger)
            }
        }
    }

    private func directionRow(_ direction: SwipeDirection) -> some View {
        NavigationLink {
            SwipeBindingPickerView(
                direction: direction,
                current: manager.binding(for: direction),
                onSelect: { binding in
                    manager.setBinding(binding, for: direction)
                }
            )
            .settingsCloseItem()
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(systemName: direction == .left ? "arrow.left" : "arrow.right")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(direction == .left ? "Left Swipe" : "Right Swipe")
                            .foregroundStyle(.primary)
                        SettingPinTag(Settings.Gestures.swipeBindings.erased)
                    }
                    Text(manager.binding(for: direction).displaySummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .themedRow()
        .settingContextMenu(Settings.Gestures.swipeBindings)
    }

    private var captureModeNoteSection: some View {
        Section {
            EmptyView()
        } footer: {
            #if targetEnvironment(macCatalyst)
            Text("Two-finger trackpad horizontal swipes trigger these bindings. Tmux and Zellij presets work even when the multiplexer has mouse capture enabled.")
            #else
            Text("Swipes work even in mouse-capture mode — pair the Tmux/Zellij presets with mouse-on multiplexers to switch windows or tabs inside a single terminal.")
            #endif
        }
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                showingResetConfirmation = true
            } label: {
                HStack {
                    Spacer()
                    Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
                    Spacer()
                }
            }
            .themedRow()
        }
    }
}

// MARK: - Binding Picker

private struct SwipeBindingPickerView: View {
    @Environment(\.dismiss) private var dismiss

    let direction: SwipeDirection
    let current: SwipeGestureBinding
    let onSelect: (SwipeGestureBinding) -> Void
    /// The color of the area the swipe starts in, if it is for one.
    var areaColor: Binding<Color>?

    @State private var toolbarManager = KeyboardToolbarManager.shared

    private var directionTitle: String {
        direction == .left
            ? String(localized: "Left Swipe", comment: "Swipe gesture binding picker title for left swipe")
            : String(localized: "Right Swipe", comment: "Swipe gesture binding picker title for right swipe")
    }

    var body: some View {
        List {
            if let areaColor {
                Section {
                    ColorPicker("Area Color", selection: areaColor, supportsOpacity: false)
                        .themedRow()
                }
            }
            appPresetsSection
            panePresetsSection
            tmuxPresetsSection
            zellijPresetsSection
            #if !targetEnvironment(macCatalyst)
            mousePresetsSection
            #endif
            if !toolbarManager.customKeys.isEmpty {
                customKeysSection
            }
            customSequenceSection
        }
        .themedList()
        .navigationTitle(directionTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var appPresetsSection: some View {
        Section {
            ForEach([SwipeGesturePreset.none, .nextTab, .previousTab, .nextGroup, .previousGroup, .togglePaneZoom]) { preset in
                presetRow(preset)
            }
        } header: {
            Text("App")
        }
    }

    private var panePresetsSection: some View {
        Section {
            ForEach([SwipeGesturePreset.nextPane, .previousPane]) { preset in
                presetRow(preset)
            }
        } header: {
            Text("Panes")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("Moves the focus from the current split pane to the next one as you swipe, with a small map of the tab’s panes. If a pane is zoomed, the next pane is zoomed instead. On a tab with one pane, switches tabs.")
                #if !os(visionOS)
                Text("Hold Shift on a hardware keyboard while swiping to switch tabs instead.")
                #endif
            }
        }
    }

    private var tmuxPresetsSection: some View {
        Section {
            ForEach([
                SwipeGesturePreset.tmuxNextWindow,
                .tmuxPreviousWindow,
                .tmuxNextSession,
                .tmuxPreviousSession,
            ]) { preset in
                presetRow(preset)
            }
        } header: {
            Text("Tmux")
        }
    }

    private var zellijPresetsSection: some View {
        Section {
            ForEach([SwipeGesturePreset.zellijNextTab, .zellijPreviousTab]) { preset in
                presetRow(preset)
            }
        } header: {
            Text("Zellij")
        }
    }

    private var mousePresetsSection: some View {
        Section {
            presetRow(.toggleTrackpadCursor)
        } header: {
            Text("Mouse")
        } footer: {
            Text("While the trackpad cursor is on, swipe with two fingers instead of one.")
        }
    }

    private func presetRow(_ preset: SwipeGesturePreset) -> some View {
        SwipeChoiceRow(title: preset.displayName, symbol: preset.symbol, isSelected: current == .preset(preset)) {
            onSelect(.preset(preset))
            dismiss()
        }
    }

    private var customKeysSection: some View {
        Section {
            ForEach(toolbarManager.customKeys) { key in
                Button {
                    onSelect(.customKeyRef(key.id))
                    dismiss()
                } label: {
                    HStack {
                        if let iconName = key.availableIconName {
                            Image(systemName: iconName)
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                        } else {
                            Image(systemName: "keyboard")
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key.label)
                                .foregroundStyle(.primary)
                            Text(key.sequenceSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if case .customKeyRef(let id) = current, id == key.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .themedRow()
            }
        } header: {
            Text("Toolbar Custom Keys")
        } footer: {
            Text("Reuse a custom key you've already built for the keyboard toolbar.")
        }
    }

    private var customSequenceSection: some View {
        Section {
            NavigationLink {
                SwipeCustomSequenceEditor(
                    initialSteps: {
                        if case .sequence(let steps) = current { return steps }
                        return []
                    }(),
                    onSave: { steps in
                        // Editor pops itself after Save; the picker auto-updates
                        // and the user can tap back to leave.
                        onSelect(.sequence(steps))
                    }
                )
            } label: {
                HStack {
                    Image(systemName: "text.cursor")
                        .foregroundStyle(.tint)
                        .frame(width: 24)
                    if case .sequence(let steps) = current, !steps.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Custom Sequence")
                                .foregroundStyle(.primary)
                            Text(steps.map(\.displayText).joined(separator: " \u{2192} "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text("Custom Sequence\u{2026}")
                            .foregroundStyle(.primary)
                    }
                    Spacer()
                    if case .sequence = current {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                    }
                }
            }
            .themedRow()
        } header: {
            Text("Custom")
        } footer: {
            Text("Build a one-off sequence of keys, text and waits just for this swipe.")
        }
    }
}

/// One action a swipe can have, wherever swipes are set.
struct SwipeChoiceRow: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack {
                Image(systemName: symbol)
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .themedRow()
    }
}

extension SwipeGesturePreset {
    var symbol: String {
        switch self {
        case .none: return "nosign"
        case .nextTab: return "arrow.right.square"
        case .previousTab: return "arrow.left.square"
        case .nextPane: return "rectangle.righthalf.inset.filled"
        case .previousPane: return "rectangle.lefthalf.inset.filled"
        case .tmuxNextWindow, .zellijNextTab: return "rectangle.stack.badge.plus"
        case .tmuxPreviousWindow, .zellijPreviousTab: return "rectangle.stack.badge.minus"
        case .tmuxNextSession: return "macwindow.badge.plus"
        case .tmuxPreviousSession: return "macwindow"
        case .toggleTrackpadCursor: return "cursorarrow.motionlines"
        case .nextGroup: return "chevron.right.2"
        case .previousGroup: return "chevron.left.2"
        case .togglePaneZoom: return "arrow.up.left.and.arrow.down.right"
        }
    }
}

// MARK: - Custom Sequence Editor

private struct SwipeCustomSequenceEditor: View {
    @Environment(\.dismiss) private var dismiss

    let onSave: ([SequenceStep]) -> Void

    @State private var sequence: [SequenceStep]
    @State private var sheet: SequenceStepSheet?

    init(initialSteps: [SequenceStep], onSave: @escaping ([SequenceStep]) -> Void) {
        self.onSave = onSave
        _sequence = State(initialValue: initialSteps)
    }

    var body: some View {
        Form {
            SequenceStepsEditor(steps: $sequence, sheet: $sheet)
        }
        .themedList()
        .sequenceStepSheet($sheet, steps: $sequence, keyID: nil)
        .navigationTitle("Custom Sequence")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                PanelBarButton.confirm("Save") {
                    onSave(sequence)
                    dismiss()
                }
                .disabled(sequence.isEmpty || SequenceStepsEditor.problem(in: sequence, keyID: nil) != nil)
            }
        }
    }
}
