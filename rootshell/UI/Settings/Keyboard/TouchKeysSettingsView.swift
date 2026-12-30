//
//  TouchKeysSettingsView.swift
//  rootshell
//
//  What the terminal keyboard's keys do besides their own job: the flick
//  symbol, the flick with Shift, the hold list, and two-finger swipes. Keys come from the same
//  catalog as the toolbars, and edits share the toolbars' undo.
//

#if !os(visionOS) && !targetEnvironment(macCatalyst)
import SwiftUI

struct TouchKeysSettingsView: View {
    /// Opened from Toolbar Keys, whose undo history this screen adds to and must not end.
    var sharesHistory = false
    @Environment(\.undoManager) private var undoManager
    @State private var manager = KeyboardToolbarManager.shared
    @State private var historyScope = ToolbarHistoryScope()
    @State private var editing: TouchKey?
    @State private var pickingSwipe: SwipeDirection?
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Setting(Settings.Keyboard.touchTwoFingerSwipes) private var twoFingerSwipes
    @State private var chosenLayout: Layout?
    @State private var page = Model.Page.letters
    @State private var showingReset = false
    @Setting(Settings.Keyboard.touchCornerLabels) private var cornerLabels
    @Setting(Settings.Keyboard.touchFlicks) private var flicks
    @Setting(Settings.Keyboard.touchHoldSymbols) private var holdSymbols
    @Setting(Settings.Keyboard.touchLayout) private var defaultLayout
    @Setting(Settings.Keyboard.touchLayouts) private var storedLayouts

    private typealias Model = TerminalTouchKeyboardModel
    private typealias Layout = Model.Layout
    private typealias SwipeDirection = Model.TwoFingerSwipe.Direction

    private var layouts: [Layout] { defaultLayout.enabledLayouts(storedLayouts) }
    private var layout: Layout { chosenLayout.flatMap { layouts.contains($0) ? $0 : nil } ?? defaultLayout }

    var body: some View {
        List {
            previewSection
            optionsSection
            twoFingerSection
            ForEach(Array(characterRows.enumerated()), id: \.offset) { index, keys in
                Section(Self.rowTitles[index]) { keyRows(keys) }
            }
            Section {
                keyRows(actionKeys)
            } header: {
                Text("Other Keys")
            } footer: {
                Text("These start with nothing on them. Return and the 123 key take a flick or a hold. The others already do something when held, so they take only a flick.")
            }
        }
        .themedList()
        .navigationTitle("Keyboard Keys")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { moreMenu }
        }
        .navigationDestination(item: $editing) { TouchKeyEditorView(key: $0).settingsCloseItem() }
        .confirmationDialog("Reset Keyboard Keys?", isPresented: $showingReset) {
            Button("Reset", role: .destructive) {
                manager.undoably(String(localized: "Reset Keyboard Keys"), with: undoManager) {
                    manager.updateTouchKeys { $0 = TouchKeyMap() }
                }
            }
        } message: {
            Text("Every key goes back to its default symbols and accents, in every layout, and two-finger swipes send arrow keys. Custom keys are kept.")
        }
        .sheet(item: $pickingSwipe) { direction in
            TouchKeyPickerSheet(title: direction.title, offersNone: true,
                                swipe: manager.touchKeys.twoFingerAction(direction)) { output in
                setSwipe(.key(output), for: direction)
            } create: { customKey in
                setSwipe(.key(.slot(.custom(customKey.id))), for: direction, creating: customKey)
            } pickSwipe: { action in
                setSwipe(action, for: direction)
            }
            .themedSubSheet(sheetThemeColors)
        }
        .onAppear(perform: ownHistory)
        .onChange(of: undoManager, ownHistory)
    }

    private func ownHistory() {
        if !sharesHistory { historyScope.undoManager = undoManager }
    }

    /// The page's character keys, row by row.
    private var characterRows: [[TouchKey]] {
        Model.rows(page: page, layout: layout).prefix(3).map { $0.filter(\.isText).compactMap(touchKey) }
    }

    private var actionKeys: [TouchKey] {
        let keys = Model.rows(page: .letters, layout: layout, layoutKey: layouts.count > 1).joined().compactMap(touchKey)
        return Model.KeyPlace.actions.compactMap { place in keys.first { $0.place == place } }
    }

    private func touchKey(_ key: Model.Key) -> TouchKey? { TouchKey(key, page: page, layout: layout) }

    private func keyRows(_ keys: [TouchKey]) -> some View {
        ForEach(keys, id: \.self) { key in
            Button { editing = key } label: { TouchKeyRow(key: key, manager: manager) }
                .buttonStyle(.plain)
                .themedRow()
        }
    }

    private static let rowTitles = [
        String(localized: "Top Row", comment: "Keyboard keys: first row of the keyboard"),
        String(localized: "Home Row", comment: "Keyboard keys: second row of the keyboard"),
        String(localized: "Bottom Row", comment: "Keyboard keys: third row of the keyboard"),
    ]

    private var previewSection: some View {
        Section {
            if layouts.count > 1 {
                Picker("Layout", selection: Binding(get: { layout }, set: { chosenLayout = $0 })) {
                    ForEach(layouts, id: \.self) { Text($0.displayName).tag($0) }
                }
                .themedRow()
            }
            Picker("Page", selection: $page) {
                Text(layout.lettersKeyTitle).tag(Model.Page.letters)
                Text(verbatim: "123").tag(Model.Page.numbers)
                Text(verbatim: "#+=").tag(Model.Page.symbols)
            }
            .pickerStyle(.segmented)
            .themedRow()
            TouchKeysPreview(layout: layout, page: page) { editing = touchKey($0) ?? editing }
                .listRowInsets(EdgeInsets())
                .themedRow()
                // The rows below reach the same keys.
                .accessibilityHidden(true)
        } footer: {
            Text("Tap a key to choose what a flick or a hold on it does.")
        }
    }

    private var optionsSection: some View {
        Section {
            SettingDescribedToggle(
                Settings.Keyboard.touchFlicks,
                title: "Flick Up for Symbols",
                description: "A quick stroke up on a key types its symbol. Slide back down to use the key itself."
            )
            .themedRow()
            SettingDescribedToggle(
                Settings.Keyboard.touchHoldSymbols,
                title: "Hold for Symbols",
                description: "Holding a key offers its symbol first, then its accents."
            )
            .themedRow()
            Picker("Corner Labels", selection: $cornerLabels) {
                ForEach(TerminalTouchKeyboardModel.CornerLabels.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .disabled(!flicks && !holdSymbols)
            .settingContextMenu(Settings.Keyboard.touchCornerLabels)
            .themedRow()
        } footer: {
            Text("Symbols keep their places when you change layouts. Hold lists belong to each layout.")
        }
    }

    private var twoFingerSection: some View {
        Section {
            SettingDescribedToggle(
                Settings.Keyboard.touchTwoFingerSwipes,
                title: "Two-Finger Swipes",
                description: "Slide two fingers across the keys to move the cursor like a trackpad, or give a direction its own action."
            )
            .themedRow()
            if twoFingerSwipes {
                ForEach(SwipeDirection.allCases) { direction in
                    let action = manager.touchKeys.twoFingerAction(direction)
                    Button { pickingSwipe = direction } label: {
                        HStack(spacing: 12) {
                            Image(systemName: direction.symbol)
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                            Text(direction.title)
                            Spacer()
                            Text(action.name(for: direction))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .themedRow()
                }
            }
        } footer: {
            if twoFingerSwipes {
                Text("Arrow keys repeat for as long as your fingers move. Any other action runs once per swipe. A modifier you hold or tap first applies to the whole swipe. Cursor Speed in Terminal settings also applies here.")
            }
        }
    }

    private func setSwipe(_ action: TwoFingerAction, for direction: SwipeDirection, creating customKey: CustomKey? = nil) {
        manager.undoably(String(localized: "Change Two-Finger Swipe"), with: undoManager) {
            if let customKey { manager.addCustomKey(customKey) }
            manager.updateTouchKeys { $0.setTwoFingerAction(action, for: direction) }
        }
    }

    private var moreMenu: some View {
        // Read here so the Undo and Redo rows are redrawn when the history changes.
        let _ = manager.historyRevision
        return MenuWithIcons {
            Button { undoManager?.undo() } label: {
                Label(undoManager?.undoMenuItemTitle ?? String(localized: "Undo"), systemImage: "arrow.uturn.backward")
            }
            .disabled(undoManager?.canUndo != true)
            Button { undoManager?.redo() } label: {
                Label(undoManager?.redoMenuItemTitle ?? String(localized: "Redo"), systemImage: "arrow.uturn.forward")
            }
            .disabled(undoManager?.canRedo != true)
            Divider()
            Button(role: .destructive) { showingReset = true } label: {
                Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
            }
            .disabled(manager.touchKeys.isEmpty)
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
    }
}

extension TerminalTouchKeyboardModel.TwoFingerSwipe.Direction: Identifiable {
    var id: Self { self }

    var title: String {
        switch self {
        case .left: String(localized: "Swipe Left", comment: "Two-finger swipe on the terminal keyboard")
        case .right: String(localized: "Swipe Right", comment: "Two-finger swipe on the terminal keyboard")
        case .up: String(localized: "Swipe Up", comment: "Two-finger swipe on the terminal keyboard")
        case .down: String(localized: "Swipe Down", comment: "Two-finger swipe on the terminal keyboard")
        }
    }
    var symbol: String { "arrow.\(rawValue)" }
    var arrowName: String {
        switch self {
        case .left: String(localized: "Left Arrow", comment: "What a two-finger swipe sends")
        case .right: String(localized: "Right Arrow", comment: "What a two-finger swipe sends")
        case .up: String(localized: "Up Arrow", comment: "What a two-finger swipe sends")
        case .down: String(localized: "Down Arrow", comment: "What a two-finger swipe sends")
        }
    }
}

private extension TwoFingerAction {
    func name(for direction: TerminalTouchKeyboardModel.TwoFingerSwipe.Direction) -> String {
        switch self {
        case .arrows: direction.arrowName
        case .preset(let preset): preset.displayName
        case .key(.none): String(localized: "None")
        case .key(.text(let text)): text
        case .key(.slot(let slot)): ToolbarKeyChip.label(for: slot, manager: .shared)
        }
    }
}

/// One key of the terminal keyboard, as its settings name it.
struct TouchKey: Hashable {
    let place: TerminalTouchKeyboardModel.KeyPlace
    let layout: TerminalTouchKeyboardModel.Layout
    /// What the key types; nil for a key like Return.
    let text: String?

    /// nil for a key no typing row has.
    init?(_ key: TerminalTouchKeyboardModel.Key, page: TerminalTouchKeyboardModel.Page,
          layout: TerminalTouchKeyboardModel.Layout) {
        guard let place = TerminalTouchKeyboardModel.KeyPlace(key, page: page, layout: layout) else { return nil }
        self.place = place
        self.layout = layout
        if case .text(let text) = key.action, place != .space { self.text = text } else { text = nil }
    }

    var title: String {
        switch place {
        case .letter, .character: layout.shifted(text ?? "")
        case .shift: String(localized: "Shift")
        case .delete: String(localized: "Delete", comment: "The Delete key on the terminal keyboard")
        case .space: String(localized: "Space", comment: "The Space key on the terminal keyboard")
        case .return: String(localized: "Return", comment: "The Return key on the terminal keyboard")
        case .page: String(localized: "123 Key", comment: "The key that changes pages on the terminal keyboard")
        case .keyboard: String(localized: "Keyboard Switch", comment: "The terminal keyboard's key for Apple's keyboard")
        case .globe: String(localized: "Globe Key", comment: "The terminal keyboard's key for the next layout")
        }
    }
}

// MARK: - Rows

private struct TouchKeyRow: View {
    let key: TouchKey
    let manager: KeyboardToolbarManager

    var body: some View {
        let map = manager.touchKeys
        HStack(spacing: 14) {
            if key.text != nil {
                Text(key.title)
                    .font(.title3.weight(.medium))
                    .frame(width: 28)
            } else {
                Text(key.title)
                    .frame(minWidth: 72, alignment: .leading)
            }
            flick("arrow.up", map.flick(at: key.place, shifted: false))
            flick("shift", map.flick(at: key.place, shifted: true))
            Spacer(minLength: 0)
            if map.isCustomized(key.place, text: key.text, layout: key.layout) {
                Text("Customized")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func flick(_ symbol: String, _ output: TouchKeyOutput) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel(symbol == "shift" ? Text("Shift and flick") : Text("Flick"))
            TouchKeyBadge(output: output)
        }
    }
}

/// What a key does, as the toolbar lists draw their keys.
private struct TouchKeyBadge: View {
    let output: TouchKeyOutput
    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        switch output {
        case .slot(let slot):
            ToolbarKeyBadge(slot: slot)
                .accessibilityLabel(ToolbarKeyChip.label(for: slot, manager: .shared))
        case .text(let text):
            cap { Text(text).font(.system(size: 15, design: .monospaced)).foregroundStyle(.tint) }
        case .none:
            cap { Image(systemName: "minus").font(.caption).foregroundStyle(.tertiary) }
                .accessibilityLabel("None")
        }
    }

    private func cap(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(width: 28, height: 28)
            .background(sheetThemeColors?.rowBackground ?? Color(uiColor: .tertiarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Editor

struct TouchKeyEditorView: View {
    let key: TouchKey

    @Environment(\.undoManager) private var undoManager
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var manager = KeyboardToolbarManager.shared
    @State private var picking: Target?
    @State private var editMode = EditMode.inactive

    private enum Target: Identifiable {
        case flick, shifted, hold
        var id: Self { self }
    }

    private struct HoldRow: Identifiable {
        let index: Int
        let output: TouchKeyOutput
        var id: TouchKeyOutput { output }
    }

    private var map: TouchKeyMap { manager.touchKeys }
    private var hold: [TouchKeyOutput] {
        map.customHold(at: key.place, text: key.text, layout: key.layout)
            ?? TouchKeyMap.defaultHold(for: key.text, layout: key.layout)
    }

    var body: some View {
        List {
            Section {
                row("Flick Up", map.flick(at: key.place, shifted: false)) { picking = .flick }
                row("Shift and Flick Up", map.flick(at: key.place, shifted: true)) { picking = .shifted }
            } header: {
                Text("Flick")
            } footer: {
                Text("Shift gives the symbol’s US keyboard pair unless you choose another.")
            }
            if key.place.takesHold { holdSection }
            Section {
                Button("Reset \(key.title)", role: .destructive) {
                    edit(String(localized: "Reset Key")) { $0.reset(key.place, text: key.text, layout: key.layout) }
                }
                .disabled(!map.isCustomized(key.place, text: key.text, layout: key.layout))
                .themedRow()
            }
        }
        .themedList()
        .navigationTitle(key.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if key.place.takesHold {
                ToolbarItem(placement: .navigationBarTrailing) { EditButton() }
            }
        }
        .environment(\.editMode, $editMode)
        .sheet(item: $picking) { target in
            TouchKeyPickerSheet(title: title(for: target), offersNone: target != .hold) { output in
                pick(output, for: target)
            } create: { customKey in
                pick(.slot(.custom(customKey.id)), for: target, creating: customKey)
            }
            .themedSubSheet(sheetThemeColors)
        }
    }

    private var holdSection: some View {
            Section {
                ForEach(hold.enumerated().map { HoldRow(index: $0.offset, output: $0.element) }) { item in
                    HStack(spacing: 12) {
                        TouchKeyBadge(output: item.output)
                        if let name = name(of: item.output) { Text(name) }
                    }
                    .themedRow()
                }
                .onMove { source, destination in
                    editHold(String(localized: "Move Hold Choice")) { $0.move(fromOffsets: source, toOffset: destination) }
                }
                .onDelete { offsets in
                    editHold(String(localized: "Remove Hold Choice")) { $0.remove(atOffsets: offsets) }
                }
                Button { picking = .hold } label: {
                    Label("Add Character or Key", systemImage: "plus.circle")
                }
                .themedRow()
            } header: {
                Text("Hold")
            } footer: {
                if key.text == nil {
                    Text("With Hold for Symbols on, the flick symbol comes first and these follow.")
                } else {
                    Text("With Hold for Symbols on, the flick symbol comes first and these follow. This list is for \(key.layout.displayName).")
                }
            }
    }

    private func row(_ title: LocalizedStringKey, _ output: TouchKeyOutput, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                Spacer()
                if let name = name(of: output) {
                    Text(name)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                TouchKeyBadge(output: output)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .themedRow()
    }

    /// nil for a character its badge already shows.
    private func name(of output: TouchKeyOutput) -> String? {
        switch output {
        case .none: String(localized: "None")
        case .text(let text): key.layout.variantAccessibilityName(text)
        case .slot(let slot): ToolbarKeyChip.label(for: slot, manager: manager)
        }
    }

    private func title(for target: Target) -> String {
        switch target {
        case .flick: String(localized: "Flick Up on \(key.title)")
        case .shifted: String(localized: "Shift and Flick Up on \(key.title)")
        case .hold: String(localized: "Hold \(key.title)")
        }
    }

    /// `customKey` is made for this edit, so undoing the edit removes it too.
    private func edit(_ name: String, creating customKey: CustomKey? = nil, _ change: (inout TouchKeyMap) -> Void) {
        manager.undoably(name, with: undoManager) {
            if let customKey { manager.addCustomKey(customKey) }
            manager.updateTouchKeys(change)
        }
    }

    private func editHold(_ name: String, creating customKey: CustomKey? = nil, _ change: (inout [TouchKeyOutput]) -> Void) {
        var list = hold
        change(&list)
        edit(name, creating: customKey) { $0.setHold(list, at: key.place, text: key.text, layout: key.layout) }
    }

    private func pick(_ output: TouchKeyOutput, for target: Target, creating customKey: CustomKey? = nil) {
        switch target {
        case .flick, .shifted:
            edit(String(localized: "Change Flick"), creating: customKey) { $0.setFlick(output, shifted: target == .shifted, at: key.place) }
        case .hold:
            editHold(String(localized: "Add Hold Choice"), creating: customKey) { list in
                list.removeAll { $0 == output }
                list.append(output)
            }
        }
    }
}

// MARK: - Picker

/// Any character, or any key a typing key can hold.
private struct TouchKeyPickerSheet: View {
    let title: String
    let offersNone: Bool
    /// Set for a two-finger swipe, which can also move the cursor, tabs or panes.
    var swipe: TwoFingerAction?
    let pick: (TouchKeyOutput) -> Void
    /// Saves a new custom key and picks it.
    let create: (CustomKey) -> Void
    var pickSwipe: (TwoFingerAction) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var manager = KeyboardToolbarManager.shared
    @State private var search = ""
    @State private var character = ""

    var body: some View {
        NavigationStack {
            List {
                if let swipe { swipeSections(swipe) }
                if search.isEmpty {
                    Section {
                        HStack {
                            TextField("Any Character", text: $character)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .onChange(of: character) { _, text in
                                    // One key types one character: the last one entered.
                                    if text.count > 1 { character = String(text.suffix(1)) }
                                }
                                .onSubmit(useCharacter)
                            Button("Use", action: useCharacter)
                                .disabled(!isUsable)
                        }
                        .themedRow()
                        if offersNone {
                            Button { choose(.none) } label: {
                                Label("None", systemImage: "minus.circle")
                            }
                            .themedRow()
                        }
                    } header: {
                        Text("Character")
                    }
                }
                ForEach(ToolbarKeyGroup.all(for: .terminal, manager: manager, matching: search, where: \.fitsTouchKey)) { group in
                    Section(group.title) {
                        ForEach(group.slots, id: \.self) { slot in
                            Button { choose(output(for: slot)) } label: {
                                HStack(spacing: 12) {
                                    ToolbarKeyBadge(slot: slot)
                                    Text(ToolbarKeyChip.label(for: slot, manager: manager))
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .themedRow()
                        }
                        if group.offersNew {
                            NavigationLink {
                                CustomKeyEditorView(context: .terminal, onSave: { key in
                                    create(key)
                                    dismiss()
                                })
                            } label: {
                                Label("New Custom Key", systemImage: "plus.circle")
                            }
                            .themedRow()
                        }
                    }
                }
            }
            .themedList()
            .searchable(text: $search, prompt: "Search Keys")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel") { dismiss() }
                }
            }
        }
    }

    /// `none` has its own row, and the trackpad cursor is a toolbar key.
    private static let swipePresets = SwipeGesturePreset.allCases.filter { $0 != .none && $0 != .toggleTrackpadCursor }

    @ViewBuilder
    private func swipeSections(_ current: TwoFingerAction) -> some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            Section { swipeRow(.arrows, String(localized: "Arrow Keys"), symbol: "arrow.up.and.down.and.arrow.left.and.right", current) }
        }
        let presets = Self.swipePresets.filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) }
        if !presets.isEmpty {
            Section("Tabs, Panes, and Multiplexers") {
                ForEach(presets) { swipeRow(.preset($0), $0.displayName, symbol: $0.symbol, current) }
            }
        }
    }

    private func swipeRow(_ action: TwoFingerAction, _ title: String, symbol: String, _ current: TwoFingerAction) -> some View {
        SwipeChoiceRow(title: title, symbol: symbol, isSelected: action == current) {
            pickSwipe(action)
            dismiss()
        }
    }

    private var isUsable: Bool { character.first.map { !$0.isWhitespace } ?? false }

    private func useCharacter() {
        guard isUsable else { return }
        choose(.text(character))
    }

    /// A symbol key is its character, so Shift still finds its pair.
    private func output(for slot: KeySlot) -> TouchKeyOutput {
        if let id = slot.keyID, id.category == .symbol { return .text(id.keyValue) }
        return .slot(slot)
    }

    private func choose(_ output: TouchKeyOutput) {
        pick(output)
        dismiss()
    }
}

// MARK: - Preview

/// The keyboard in the user's style. A tap picks a key instead of pressing it.
private struct TouchKeysPreview: UIViewRepresentable {
    let layout: TerminalTouchKeyboardModel.Layout
    let page: TerminalTouchKeyboardModel.Page
    let onPick: (TerminalTouchKeyboardModel.Key) -> Void

    final class Host: UIView, TerminalTouchKeyboardHost {
        let keyboard = TerminalTouchKeyboardView(textFieldMode: .toolbarCarried)
        var onPick: ((TerminalTouchKeyboardModel.Key) -> Void)?

        init() {
            super.init(frame: .zero)
            keyboard.isEmbeddedPreview = true
            keyboard.useContainerSizing()
            keyboard.translatesAutoresizingMaskIntoConstraints = true
            keyboard.isUserInteractionEnabled = false
            // No animated backdrop for a settings row.
            keyboard.setBackgroundEffectSurface(nil)
            keyboard.host = self
            keyboard.onHeightChanged = { [weak self] in self?.invalidateIntrinsicContentSize() }
            addSubview(keyboard)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var intrinsicContentSize: CGSize { keyboard.intrinsicContentSize }
        override func layoutSubviews() {
            super.layoutSubviews()
            keyboard.frame = bounds
        }
        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            if let key = keyboard.typingKey(at: tap.location(in: keyboard)) { onPick?(key) }
        }

        var touchKeyboardThemeColors: ThemeManager.ThemeInfo.ThemeColors? {
            let (name, _) = ThemeOverrideManager.shared.resolveTheme(tabId: nil, windowId: nil)
            return ThemeManager.shared.themeInfo(for: name)?.colors
        }
        var touchKeyboardCanSend: Bool { false }
        var touchKeyboardSuggestionContext: TerminalTouchKeyboardModel.SuggestionContext? { nil }
        func touchKeyboardInsert(_ text: String) {}
        func touchKeyboardSend(_ key: String, modifiers: KeyModifiers, shifted: Character?) {}
        func touchKeyboardAccept(_ text: String, context: TerminalTouchKeyboardModel.SuggestionContext) {}
        func touchKeyboardInvalidateSuggestions() {}
    }

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ host: Host, context: Context) {
        host.onPick = onPick
        var state = host.keyboard.presentationState
        guard state.layout != layout || state.page != page else { return }
        state.layout = layout
        state.page = page
        host.keyboard.restorePresentationState(state)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Host, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return CGSize(width: width, height: uiView.intrinsicContentSize.height)
    }
}
#endif
