#if canImport(FluidAudio) && !CHINA_BUILD
//
//  DictationCleanupSettingsView.swift
//  rootshell
//
//  AI Cleanup: which model edits dictated text, how far it may go, and what it
//  gets to see. Opened from both Dictation and AI Agent settings.
//

import SwiftUI

struct DictationCleanupSettingsView: View {
    @Setting(Settings.Dictation.cleanupEnabled) private var enabled
    @Setting(Settings.Dictation.cleanupModel) private var modelID
    @Setting(Settings.Dictation.cleanupReasoning) private var reasoning
    @Setting(Settings.Dictation.cleanupLevel) private var level
    @Setting(Settings.Dictation.cleanupInstructions) private var instructions
    @State private var draft = ""
    @FocusState private var editingInstructions: Bool
    private var credentials: AICredentialsManager { .shared }

    private var models: [AIProviderModel] { credentials.allAvailableModels }
    private var model: AIProviderModel? { models.first { $0.id == modelID } }

    var body: some View {
        List {
            enableSection
            if enabled, !models.isEmpty {
                modelSection
                levelSection
                contextSection
                instructionsSection
            }
        }
        .themedList()
        .navigationTitle("AI Cleanup")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            draft = instructions
            if enabled { chooseModelIfNeeded() }
        }
        .onChange(of: instructions) { _, value in if !editingInstructions { draft = value } }
        .onChange(of: editingInstructions) { _, editing in if !editing { saveInstructions() } }
        .onDisappear(perform: saveInstructions)
    }

    // MARK: - Sections

    private var enableSection: some View {
        Section {
            SettingToggle(Settings.Dictation.cleanupEnabled, title: "AI Cleanup", icon: "sparkles") { on in
                if on { chooseModelIfNeeded() }
            }
            .themedRow()
            if enabled, models.isEmpty {
                NavigationLink {
                    AIAgentSettingsView()
                        .settingsCloseItem()
                } label: {
                    Text("Set Up an AI Provider")
                }
                .themedRow()
            }
        } footer: {
            Text("An AI model corrects dictated text before you use it. Speech is still recognized on this device and audio never leaves it, but the text is sent to the model's provider. If cleanup fails or takes too long, your words are kept as recognized.")
        }
    }

    private var modelSection: some View {
        Section {
            Picker(selection: $modelID) {
                if model == nil {
                    Text(modelID.isEmpty ? String(localized: "Select a model")
                         : String(localized: "\(modelID) (unavailable)")).tag(modelID)
                }
                ForEach(models) { model in
                    Text(model.displayName).tag(model.id)
                }
            } label: {
                Text("Model").settingRow(Settings.Dictation.cleanupModel)
            }
            .themedRow()

            if let model {
                Picker(selection: reasoningSelection(for: model)) {
                    if let fastest = model.fastestReasoning {
                        Text("Fastest (\(fastest.displayName))").tag("")
                    } else {
                        Text("Model Default").tag("")
                    }
                    ForEach(model.reasoningLadder, id: \.self) { effort in
                        Text(effort.displayName).tag(effort.rawValue)
                    }
                } label: {
                    Text("Reasoning").settingRow(Settings.Dictation.cleanupReasoning)
                }
                .themedRow()
            }
        } header: {
            SettingGroupHeader("Model", group: .dictation)
        } footer: {
            Text("A small, fast model with little reasoning suits this best. More reasoning makes you wait after every phrase.")
        }
    }

    private var levelSection: some View {
        Section {
            Picker(selection: $level) {
                ForEach(DictationCleanupLevel.allCases, id: \.self) { value in
                    VStack(alignment: .leading) {
                        Text(value.displayName)
                        Text(value.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(value)
                }
            } label: {
                Text("Cleanup Level").settingRow(Settings.Dictation.cleanupLevel)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .themedRow()

            SettingDescribedToggle(Settings.Dictation.cleanupCommands, title: "Clean Up Shell Commands",
                                   description: "Fixes misheard commands, or describe what you want, like “list git branches by date”, and get the command. In Preview it waits for you to tap Run. Never used in Hands-Free, where it would run unseen.")
                .themedRow()
        } header: {
            SettingGroupHeader("Cleanup Level", group: .dictation)
        } footer: {
            Text("The level applies to agent prompts and prose. Shell commands you dictate word for word are written as spoken.")
        }
    }

    private var contextSection: some View {
        Section {
            SettingDescribedToggle(Settings.Dictation.cleanupTerminalOutput, title: "Use Recent Terminal Output",
                                   description: "Sends up to 200 lines of recent output and scrollback with each phrase, so branch, file and host names are spelled right.")
                .themedRow()
        } header: {
            SettingGroupHeader("Context", group: .dictation)
        } footer: {
            Text("Obvious passwords, keys and tokens, and your Auto-Redact strings, are removed first. That can miss secrets that look like ordinary words, so leave this off for sensitive work. The terms in your Vocabulary list are always sent.")
        }
    }

    private var instructionsSection: some View {
        Section {
            TextField("Use British spelling", text: $draft, axis: .vertical)
                .lineLimit(2...6)
                .focused($editingInstructions)
                .themedRow()
        } header: {
            SettingGroupHeader("Instructions", group: .dictation)
        } footer: {
            Text("Optional preferences for the edited text, such as spelling, names or tone.")
        }
    }

    // MARK: - Actions

    /// Shows the level in use when the stored one is not on this model's ladder.
    private func reasoningSelection(for model: AIProviderModel) -> Binding<String> {
        Binding(
            get: { reasoning.isEmpty ? "" : model.reasoning(forStored: reasoning)?.rawValue ?? "" },
            set: { reasoning = $0 })
    }

    /// Only a first choice is made for the user. A model that went missing may have been a local one,
    /// and replacing it could send their text somewhere they never picked.
    private func chooseModelIfNeeded() {
        guard modelID.isEmpty, let suggested = DictationCleanupService.suggestedModelID else { return }
        modelID = suggested
    }

    private func saveInstructions() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text != instructions { instructions = text }
    }
}

/// The row that opens AI Cleanup, shared by both settings screens.
struct DictationCleanupLink: View {
    let title: LocalizedStringKey
    @Setting(Settings.Dictation.cleanupEnabled) private var enabled

    var body: some View {
        NavigationLink {
            DictationCleanupSettingsView()
                .settingsCloseItem()
        } label: {
            LabeledContent {
                Text(verbatim: status)
            } label: {
                Text(title).settingRow(Settings.Dictation.cleanupEnabled)
            }
        }
        .themedRow()
    }

    private var status: String {
        guard enabled else { return String(localized: "Off") }
        return DictationCleanupService.model?.displayName ?? String(localized: "No Model")
    }
}
#endif
