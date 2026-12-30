//
//  CustomKeyEditorView.swift
//  rootshell
//
//  Editor for creating and modifying custom toolbar keys.
//  Supports multi-step sequences of key combos and text.
//

import SwiftUI

struct CustomKeyEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetThemeColors) private var sheetThemeColors

    let existingKey: CustomKey?
    let onSave: (CustomKey) -> Void
    let onDelete: (() -> Void)?
    /// Only a terminal toolbar on iPhone and iPad shows keys for one input.
    private let offersKeyboardOnce: Bool

    enum ActionType: String, CaseIterable {
        case text = "Text"
        case keyCombo = "Key Combo"
        case sequence = "Sequence"

        var displayName: String {
            switch self {
            case .text: return String(localized: "Text", comment: "Custom key action type: text input")
            case .keyCombo: return String(localized: "Key Combo", comment: "Custom key action type: key combination")
            case .sequence: return String(localized: "Sequence", comment: "Custom key action type: multi-step sequence")
            }
        }
    }

    enum ActiveSheet: Identifiable {
        case keyCombo
        case iconPicker

        var id: Self { self }
    }

    @State private var label: String
    @State private var iconName: String?
    @State private var colorHex: String?
    @State private var actionType: ActionType
    @State private var quickText: String
    @State private var quickTextReturn: Bool
    @State private var singleCombo: SequenceStep.KeyCombo?
    @State private var sequence: [SequenceStep]
    @State private var activeSheet: ActiveSheet?
    @State private var stepSheet: SequenceStepSheet?
    @State private var showingDeleteConfirmation = false
    @State private var showsKeyboardOnce: Bool
    @State private var abbreviation: String

    /// `context` is the toolbar whose settings opened the editor.
    init(existingKey: CustomKey? = nil, context: ToolbarContext, onSave: @escaping (CustomKey) -> Void,
         onDelete: (() -> Void)? = nil) {
        self.existingKey = existingKey
        self.onSave = onSave
        self.onDelete = onDelete
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        // Keys are shared by every toolbar; keep an existing flag editable anywhere.
        offersKeyboardOnce = context == .terminal || existingKey?.showsKeyboardOnce == true
            || existingKey?.abbreviation != nil
        #else
        offersKeyboardOnce = false
        #endif
        _label = State(initialValue: existingKey?.label ?? "")
        _iconName = State(initialValue: existingKey?.iconName)
        _colorHex = State(initialValue: existingKey?.colorHex)
        _sequence = State(initialValue: existingKey?.sequence ?? [])
        _showsKeyboardOnce = State(initialValue: existingKey?.showsKeyboardOnce ?? false)
        _abbreviation = State(initialValue: existingKey?.abbreviation ?? "")

        // Detect action type from existing key's sequence
        if let existing = existingKey {
            let steps = existing.sequence
            let returnKey = SequenceStep.keyCombo(SequenceStep.KeyCombo(modifiers: [], key: .special(.returnKey)))

            // A single key combo (not a bare Return)
            if steps.count == 1, case .keyCombo(let combo) = steps[0], steps[0] != returnKey {
                _actionType = State(initialValue: .keyCombo)
                _singleCombo = State(initialValue: combo)
                _quickText = State(initialValue: "")
                _quickTextReturn = State(initialValue: true)
                return
            }

            // One line of text, with or without Return after it
            if case .text(let text) = steps.first, !text.contains("\n"), steps.count == 1 || steps == [steps[0], returnKey] {
                _actionType = State(initialValue: .text)
                _singleCombo = State(initialValue: nil)
                _quickText = State(initialValue: text)
                _quickTextReturn = State(initialValue: steps.count == 2)
                return
            }

            // Everything else is a sequence
            _actionType = State(initialValue: steps.isEmpty ? .text : .sequence)
            _singleCombo = State(initialValue: nil)
            _quickText = State(initialValue: "")
            _quickTextReturn = State(initialValue: true)
        } else {
            _actionType = State(initialValue: .text)
            _singleCombo = State(initialValue: nil)
            _quickText = State(initialValue: "")
            _quickTextReturn = State(initialValue: true)
        }
    }

    private var canSave: Bool {
        let hasLabel = !label.trimmingCharacters(in: .whitespaces).isEmpty
        if abbreviationProblem != nil { return false }
        if actionType == .sequence, SequenceStepsEditor.problem(in: sequence, keyID: existingKey?.id) != nil { return false }
        // A one-shot key may send nothing before showing the keyboard.
        if offersKeyboardOnce && showsKeyboardOnce { return hasLabel }
        switch actionType {
        case .text:
            return hasLabel && !quickText.isEmpty
        case .keyCombo:
            return hasLabel && singleCombo != nil
        case .sequence:
            return hasLabel && !sequence.isEmpty
        }
    }

    /// nil when the abbreviation is empty or fine.
    private var abbreviationProblem: String? {
        guard !abbreviation.isEmpty else { return nil }
        guard KeyMacro.isUsableAbbreviation(abbreviation) else {
            return String(localized: "Use \(KeyMacro.abbreviationRange.lowerBound) to \(KeyMacro.abbreviationRange.upperBound) letters, digits or symbols, with no spaces.")
        }
        let other = KeyboardToolbarManager.shared.customKeys.first { $0.abbreviation == abbreviation && $0.id != existingKey?.id }
        return other.map { String(localized: "“\($0.label)” already uses this abbreviation.") }
    }

    /// Build the effective sequence from the current action type
    private var effectiveSequence: [SequenceStep] {
        switch actionType {
        case .text:
            guard !quickText.isEmpty else { return [] }
            var steps: [SequenceStep] = [.text(quickText)]
            if quickTextReturn {
                steps.append(.keyCombo(SequenceStep.KeyCombo(
                    modifiers: [],
                    key: .special(.returnKey)
                )))
            }
            return steps
        case .keyCombo:
            guard let combo = singleCombo else { return [] }
            return [.keyCombo(combo)]
        case .sequence:
            return sequence
        }
    }

    var body: some View {
        Form {
            buttonLabelSection
            actionTypeSection

            switch actionType {
            case .text:
                textSection
            case .keyCombo:
                keyComboSection
            case .sequence:
                SequenceStepsEditor(steps: $sequence, keyID: existingKey?.id, sheet: $stepSheet)
            }

            if offersKeyboardOnce {
                abbreviationSection
                keyboardSection
            }
            iconSection
            colorSection
            previewSection

            if onDelete != nil {
                deleteSection
            }
        }
        .themedList()
        .navigationTitle(existingKey != nil ? "Edit Custom Key" : "New Custom Key")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                PanelBarButton.confirm("Save") {
                    save()
                }
                .disabled(!canSave)
            }
        }
        .sequenceStepSheet($stepSheet, steps: $sequence, keyID: existingKey?.id)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .keyCombo:
                KeyComboPickerSheet(initialCombo: singleCombo, confirmLabel: singleCombo == nil ? "Add" : "Done") {
                    singleCombo = $0
                }
                .themedSubSheet(sheetThemeColors)
            case .iconPicker:
                SFSymbolPickerSheet(selectedIcon: $iconName)
                    .themedSubSheet(sheetThemeColors)
            }
        }
        .confirmationDialog("Delete Custom Key?", isPresented: $showingDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                onDelete?()
                dismiss()
            }
        }
        .onChange(of: actionType) { oldValue, newValue in
            migrateData(from: oldValue, to: newValue)
        }
    }

    // MARK: - Sections

    private var buttonLabelSection: some View {
        Section {
            TextField("Label", text: $label)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .themedRow()
        } header: {
            Text("Button Label")
        } footer: {
            Text("First 2 characters shown on the toolbar button when there's no icon.")
        }
    }

    private var actionTypeSection: some View {
        Section {
            Picker("Action Type", selection: $actionType) {
                ForEach(ActionType.allCases, id: \.self) { type in
                    Text(type.displayName).tag(type)
                }
            }
            .pickerStyle(.segmented)
            .themedRow()
        }
    }

    private var textSection: some View {
        Section {
            TextField("Text to send", text: $quickText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .themedRow()

            Toggle("Press Return after text", isOn: $quickTextReturn)
                .themedRow()
        } header: {
            Text("Text to Send")
        } footer: {
            Text("Sent as terminal input when you tap the button.")
        }
    }

    private var keyComboSection: some View {
        Section {
            if let combo = singleCombo {
                HStack {
                    Text(combo.displayText)
                        .font(.system(.body, design: .monospaced))
                    Spacer()
                    Button("Change") {
                        activeSheet = .keyCombo
                    }
                    .font(.subheadline)
                }
                .themedRow()
            } else {
                Button {
                    activeSheet = .keyCombo
                } label: {
                    Label("Choose Key Combo", systemImage: "command")
                }
                .themedRow()
            }
        } header: {
            Text("Key Combination")
        } footer: {
            Text("A single key combo sent when you tap the button.")
        }
    }

    private var iconSection: some View {
        Section {
            Button {
                activeSheet = .iconPicker
            } label: {
                HStack {
                    Text("Icon")
                        .foregroundStyle(.primary)
                    Spacer()
                    if let iconName {
                        Image(systemName: iconName)
                            .foregroundStyle(.secondary)
                        Text(iconName)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    } else {
                        Text("None")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .themedRow()

            if iconName != nil {
                Button("Remove Icon", role: .destructive) {
                    iconName = nil
                }
                .themedRow()
            }
        } header: {
            Text("Icon (Optional)")
        } footer: {
            Text("Pick an SF Symbol, or leave blank for text label.")
        }
    }

    private var colorSection: some View {
        Section {
            Toggle("Own Color", isOn: Binding(
                get: { colorHex != nil },
                // Starts from the color custom keys take by key type.
                set: { colorHex = $0 ? SettingsStore.shared.value(Settings.KeyboardToolbar.glyphColorCustomKeys) : nil }
            ))
            .themedRow()

            if let colorHex {
                ColorPicker("Color", selection: Binding(
                    get: { Color(hex: colorHex) ?? .accentColor },
                    set: { self.colorHex = UIColor($0).hexString }
                ), supportsOpacity: false)
                .themedRow()
            }
        } header: {
            Text("Color (Optional)")
        } footer: {
            Text("Colors this key's icon or label on every toolbar, in place of the toolbar's key colors.")
        }
    }

    private var abbreviationSection: some View {
        Section {
            TextField("Abbreviation", text: $abbreviation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .themedRow()
        } header: {
            Text("Abbreviation (Optional)")
        } footer: {
            if let abbreviationProblem {
                Text(abbreviationProblem).foregroundStyle(.red)
            } else {
                Text("Type it on the terminal keyboard and this key appears above the letters. Tap it there to replace the abbreviation. Nothing expands on its own.")
            }
        }
    }

    private var keyboardSection: some View {
        Section {
            Toggle("Show Keyboard for One Key", isOn: $showsKeyboardOnce)
                .themedRow()
        } footer: {
            Text("On the Terminal toolbar with the keyboard hidden, tapping this key sends its action, then shows the keyboard until you type one key.")
        }
    }

    private var previewSection: some View {
        Section {
            let summary = CustomKey.summary(of: effectiveSequence, showsKeyboardOnce: showsKeyboardOnce)
            if summary.isEmpty {
                Text("Empty sequence")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                    .themedRow()
            } else {
                Text(summary)
                    .font(.system(.body, design: .monospaced))
                    .themedRow()
            }
        } header: {
            Text("Preview")
        }
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                showingDeleteConfirmation = true
            } label: {
                HStack {
                    Spacer()
                    Label("Delete Custom Key", systemImage: "trash")
                    Spacer()
                }
            }
            .themedRow()
        }
    }

    // MARK: - Helpers

    private func migrateData(from oldValue: ActionType, to newValue: ActionType) {
        switch (oldValue, newValue) {
        case (.text, .sequence):
            // Seed sequence from quick text
            if !quickText.isEmpty {
                sequence = effectiveSequenceForText()
                quickText = ""
            }
        case (.keyCombo, .sequence):
            // Seed sequence from single combo
            if let combo = singleCombo {
                sequence = [.keyCombo(combo)]
                singleCombo = nil
            }
        default:
            break
        }
    }

    /// Build sequence from text fields (used during migration)
    private func effectiveSequenceForText() -> [SequenceStep] {
        guard !quickText.isEmpty else { return [] }
        var steps: [SequenceStep] = [.text(quickText)]
        if quickTextReturn {
            steps.append(.keyCombo(SequenceStep.KeyCombo(
                modifiers: [],
                key: .special(.returnKey)
            )))
        }
        return steps
    }

    private func save() {
        let key = CustomKey(
            id: existingKey?.id ?? UUID(),
            label: label.trimmingCharacters(in: .whitespaces),
            iconName: iconName,
            sequence: effectiveSequence,
            colorHex: colorHex,
            showsKeyboardOnce: showsKeyboardOnce,
            abbreviation: abbreviation.isEmpty ? nil : abbreviation
        )
        onSave(key)
        dismiss()
    }
}


// MARK: - SF Symbol Picker Sheet

private struct SFSymbolPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Binding var selectedIcon: String?
    @State private var searchText = ""

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if trimmedSearch.isEmpty {
                        ForEach(ToolbarSymbolCatalog.categories) { category in
                            Text(category.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                            symbolGrid(category.entries)
                        }
                    } else {
                        searchResults
                    }
                }
                .padding()
            }
            .background {
                if let sheetThemeColors {
                    sheetThemeColors.background.ignoresSafeArea()
                }
            }
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search symbols")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Choose Icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let results = ToolbarSymbolCatalog.search(trimmedSearch)
        if results.isEmpty {
            ContentUnavailableView {
                Label("No Symbols Found", systemImage: "magnifyingglass")
            } description: {
                Text("To use any other SF Symbol, enter its full name.")
            }
            .padding(.top, 40)
        } else {
            symbolGrid(results)
        }
    }

    private func symbolGrid(_ entries: [ProfileIconEntry]) -> some View {
        ProfileIconGrid(entries: entries, selectedIcon: selectedIcon,
                        accent: sheetThemeColors?.accentColor ?? .accentColor) { symbol in
            selectedIcon = symbol
            dismiss()
        }
    }
}
