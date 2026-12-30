//
//  SequenceStepsEditor.swift
//  rootshell
//
//  The steps of a custom key or a swipe, and the sheets that make each kind.
//  Form sections, so each editor puts its own settings around them.
//

import SwiftUI

struct SequenceStepsEditor: View {
    @Binding var steps: [SequenceStep]
    /// The custom key these steps belong to, which they cannot run.
    var keyID: UUID?
    /// Shown by `sequenceStepSheet` on the form.
    @Binding var sheet: SequenceStepSheet?

    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var manager = KeyboardToolbarManager.shared

    /// Why these steps would not run as they are.
    static func problem(in steps: [SequenceStep], keyID: UUID?) -> KeyMacro.Problem? {
        do {
            _ = try KeyMacro.flatten(steps, within: keyID.map { [$0] } ?? []) {
                KeyboardToolbarManager.shared.customKey(for: $0)?.sequence
            }
            return nil
        } catch { return error }
    }

    var body: some View {
        sequenceSection
        addStepSection
    }

    // MARK: Steps

    private var sequenceSection: some View {
        Section {
            if steps.isEmpty {
                Text("No steps yet. Add one below.")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                    .themedRow()
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(spacing: 12) {
                    Button { edit(index) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: step.unrepeated.symbol)
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                            Text(step.unrepeated.displayText)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            if step.times > 1 {
                                Text(verbatim: "\u{00D7}\(step.times)")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    stepMenu(index, step)
                }
                .themedRow()
            }
            .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { steps.remove(atOffsets: $0) }
        } header: {
            Text("Sequence")
        } footer: {
            if let problem = Self.problem(in: steps, keyID: keyID) {
                Label(problem.message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else if steps.contains(where: { $0.pauses }) {
                Text("Typing anything while the sequence waits stops it.")
            } else if steps.count > 1 {
                Text("Touch and hold a step, then drag it to change the order.")
            }
        }
    }

    private func stepMenu(_ index: Int, _ step: SequenceStep) -> some View {
        MenuWithIcons {
            if !step.pauses {
                Picker(selection: Binding(
                    get: { step.times },
                    set: { times in if steps.indices.contains(index) { steps[index] = steps[index].repeated(times) } }
                )) {
                    Text("Once").tag(1)
                    // A count typed on another device may be none of these.
                    ForEach(Set([2, 3, 4, 5, 6, 8, 10, 15, 20, 30, 50, 100, step.times]).subtracting([1]).sorted(), id: \.self) {
                        Text("\($0) Times").tag($0)
                    }
                } label: {
                    Label("Repeat", systemImage: "repeat")
                }
                .pickerStyle(.menu)
            }
            Button { steps.insert(step, at: index) } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }
            Button(role: .destructive) {
                if steps.indices.contains(index) { steps.remove(at: index) }
            } label: {
                Label("Delete", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(.secondary)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
                .accessibilityLabel("More")
        }
        .buttonStyle(.plain)
    }

    private func edit(_ index: Int) {
        let kind: SequenceStepSheet.Kind
        switch steps[index].unrepeated {
        case .keyCombo: kind = .combo
        case .text, .paste: kind = .text
        case .ask: kind = .question
        case .wait: kind = .wait
        case .run: kind = .run
        // A value has nothing to edit.
        case .insert, .repeated: return
        }
        sheet = SequenceStepSheet(kind: kind, index: index)
    }

    // MARK: Adding

    private static let quickKeys: [(label: String, key: SequenceStep.SpecialKey)] = [
        ("Return", .returnKey), ("Tab", .tab), ("Escape", .escape), ("Space", .space),
    ]

    private var addStepSection: some View {
        Section {
            HStack(spacing: 10) {
                ForEach(Self.quickKeys, id: \.key) { item in
                    Button {
                        steps.append(.keyCombo(SequenceStep.KeyCombo(modifiers: [], key: .special(item.key))))
                    } label: {
                        VStack(spacing: 2) {
                            Text(item.key.displayGlyph)
                                .font(.system(.body, design: .monospaced))
                            Text(item.label)
                                .font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(sheetThemeColors?.rowBackground ?? Color(uiColor: .tertiarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .themedRow()
            addRow("Key Combo\u{2026}", symbol: "command", kind: .combo)
            addRow("Text\u{2026}", symbol: "text.cursor", kind: .text)
            MenuWithIcons {
                ForEach(SequenceStep.Variable.allCases, id: \.self) { variable in
                    Button { steps.append(.insert(variable)) } label: {
                        Label(variable.displayName, systemImage: SequenceStep.insert(variable).symbol)
                    }
                }
            } label: {
                Label("Clipboard, Date, or Time", systemImage: "curlybraces")
            }
            .themedRow()
            addRow("Ask for a Value\u{2026}", symbol: "questionmark.bubble", kind: .question)
            addRow("Wait\u{2026}", symbol: "timer", kind: .wait)
            if manager.customKeys.contains(where: { $0.id != keyID }) {
                addRow("Run Another Custom Key\u{2026}", symbol: "arrow.turn.down.right", kind: .run)
            }
        } header: {
            Text("Add Step")
        }
    }

    private func addRow(_ title: LocalizedStringKey, symbol: String, kind: SequenceStepSheet.Kind) -> some View {
        Button { sheet = SequenceStepSheet(kind: kind) } label: { Label(title, systemImage: symbol) }
            .themedRow()
    }
}

/// The step an editor's sheet makes or changes.
struct SequenceStepSheet: Identifiable {
    enum Kind { case combo, text, question, wait, run }
    let id = UUID()
    let kind: Kind
    /// The step being edited; nil adds one.
    var index: Int?
}

extension View {
    /// Goes on the form around a `SequenceStepsEditor`: on its sections, every row would present the sheet.
    func sequenceStepSheet(_ sheet: Binding<SequenceStepSheet?>, steps: Binding<[SequenceStep]>, keyID: UUID?) -> some View {
        modifier(SequenceStepSheetModifier(sheet: sheet, steps: steps, keyID: keyID))
    }
}

private struct SequenceStepSheetModifier: ViewModifier {
    @Binding var sheet: SequenceStepSheet?
    @Binding var steps: [SequenceStep]
    let keyID: UUID?
    @Environment(\.sheetThemeColors) private var sheetThemeColors

    func body(content: Content) -> some View {
        content.sheet(item: $sheet) { editor(for: $0).themedSubSheet(sheetThemeColors) }
    }

    private func place(_ step: SequenceStep, at index: Int?) {
        if let index {
            guard steps.indices.contains(index) else { return }
            steps[index] = step.repeated(steps[index].times)
        } else {
            steps.append(step)
        }
    }

    @ViewBuilder
    private func editor(for sheet: SequenceStepSheet) -> some View {
        let step = sheet.index.flatMap { steps.indices.contains($0) ? steps[$0].unrepeated : nil }
        switch sheet.kind {
        case .combo:
            KeyComboPickerSheet(initialCombo: step.flatMap { if case .keyCombo(let combo) = $0 { combo } else { nil } },
                                confirmLabel: step == nil ? "Add" : "Done") { place(.keyCombo($0), at: sheet.index) }
        case .text:
            TextSheet(step: step) { place($0, at: sheet.index) }
        case .question:
            QuestionSheet(step: step) { place($0, at: sheet.index) }
        case .wait:
            WaitSheet(step: step) { place($0, at: sheet.index) }
        case .run:
            RunKeySheet(step: step, keyID: keyID) { place($0, at: sheet.index) }
        }
    }
}

extension SequenceStep {
    var symbol: String {
        switch self {
        case .keyCombo: "command"
        case .text: "text.cursor"
        case .paste, .insert(.clipboard): "doc.on.clipboard"
        case .insert(.date), .insert(.timestamp): "calendar"
        case .insert(.time), .insert(.unixTime): "clock"
        case .insert(.uuid): "number"
        case .ask: "questionmark.bubble"
        case .wait: "timer"
        case .run: "arrow.turn.down.right"
        case .repeated(let step, _): step.symbol
        }
    }

    var pauses: Bool {
        if case .wait = self { return true }
        return false
    }
}

// MARK: - Step sheets

/// What every step sheet has around its form.
private struct StepSheetFrame<Content: View>: View {
    let title: LocalizedStringKey
    let isNew: Bool
    let canSave: Bool
    let save: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { content }
                .themedList()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        PanelBarButton.close("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isNew ? "Add" : "Done") {
                            save()
                            dismiss()
                        }
                        .disabled(!canSave)
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct TextSheet: View {
    let isNew: Bool
    let save: (SequenceStep) -> Void
    @State private var text: String
    @State private var pastes: Bool

    init(step: SequenceStep?, save: @escaping (SequenceStep) -> Void) {
        isNew = step == nil
        self.save = save
        switch step {
        case .text(let text): _text = State(initialValue: text); _pastes = State(initialValue: false)
        case .paste(let text): _text = State(initialValue: text); _pastes = State(initialValue: true)
        default: _text = State(initialValue: ""); _pastes = State(initialValue: false)
        }
    }

    var body: some View {
        StepSheetFrame(title: "Text", isNew: isNew, canSave: !text.isEmpty) {
            save(pastes ? .paste(text) : .text(text))
        } content: {
            Section {
                TextField("Text to send", text: $text, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(3...10)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .themedRow()
                Toggle("Send as a Paste", isOn: $pastes)
                    .themedRow()
            } header: {
                Text("Text to Send")
            } footer: {
                Text("Each new line presses Return. Sent as a paste, several lines arrive together, and shells and editors that support it wait for you to press Return.")
            }
        }
    }
}

private struct QuestionSheet: View {
    let isNew: Bool
    let save: (SequenceStep) -> Void
    @State private var question: SequenceStep.Question

    init(step: SequenceStep?, save: @escaping (SequenceStep) -> Void) {
        isNew = step == nil
        self.save = save
        if case .ask(let question) = step {
            _question = State(initialValue: question)
        } else {
            _question = State(initialValue: SequenceStep.Question(prompt: ""))
        }
    }

    private var prompt: String { question.prompt.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        StepSheetFrame(title: "Ask for a Value", isNew: isNew, canSave: !prompt.isEmpty) {
            var question = question
            question.prompt = prompt
            if question.isSecret { question.initial = "" }
            save(.ask(question))
        } content: {
            Section {
                TextField("Name, such as Branch", text: $question.prompt)
                    .themedRow()
                if !question.isSecret {
                    TextField("Suggested value (optional)", text: $question.initial)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .themedRow()
                }
                Toggle("Hide What I Type", isOn: $question.isSecret)
                    .themedRow()
            } footer: {
                Text("Asks before anything is sent, then types your answer here. Steps with the same name ask once and share the answer. Answers are never saved.")
            }
        }
    }
}

private struct WaitSheet: View {
    let isNew: Bool
    let save: (SequenceStep) -> Void
    @State private var milliseconds: Int

    init(step: SequenceStep?, save: @escaping (SequenceStep) -> Void) {
        isNew = step == nil
        self.save = save
        if case .wait(let milliseconds) = step {
            _milliseconds = State(initialValue: milliseconds)
        } else {
            _milliseconds = State(initialValue: 500)
        }
    }

    private static let choices = [50, 100, 250, 500, 1000, 1500, 2000, 3000, 5000, 10_000, 20_000, 30_000, 60_000]

    var body: some View {
        StepSheetFrame(title: "Wait", isNew: isNew, canSave: true) {
            save(.wait(milliseconds: milliseconds))
        } content: {
            Section {
                Picker("Wait", selection: $milliseconds) {
                    ForEach(Set(Self.choices + [milliseconds]).sorted(), id: \.self) {
                        Text(SequenceStep.seconds($0)).tag($0)
                    }
                }
                .pickerStyle(.wheel)
                .labelsHidden()
                .themedRow()
            } footer: {
                Text("Gives a program time to start or a screen time to change before the next step.")
            }
        }
    }
}

private struct RunKeySheet: View {
    let isNew: Bool
    let keyID: UUID?
    let save: (SequenceStep) -> Void
    @State private var manager = KeyboardToolbarManager.shared
    @State private var chosen: UUID?

    init(step: SequenceStep?, keyID: UUID?, save: @escaping (SequenceStep) -> Void) {
        isNew = step == nil
        self.keyID = keyID
        self.save = save
        if case .run(let id) = step { _chosen = State(initialValue: id) }
    }

    var body: some View {
        StepSheetFrame(title: "Run Another Custom Key", isNew: isNew,
                       canSave: chosen.map { manager.customKey(for: $0) != nil } ?? false) {
            if let chosen { save(.run(chosen)) }
        } content: {
            Section {
                ForEach(manager.customKeys.filter { $0.id != keyID }) { key in
                    Button { chosen = key.id } label: {
                        HStack(spacing: 12) {
                            ToolbarKeyBadge(slot: .custom(key.id))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(key.label)
                                Text(key.sequenceSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if chosen == key.id {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .themedRow()
                }
            } footer: {
                Text("Changes you make to that key later apply here too.")
            }
        }
    }
}
