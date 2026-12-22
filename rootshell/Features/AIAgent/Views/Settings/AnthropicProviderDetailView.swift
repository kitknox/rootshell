#if !CHINA_BUILD
//
//  AnthropicProviderDetailView.swift
//  rootshell
//
//  Detail view for configuring Anthropic provider
//

import SwiftUI

struct AnthropicProviderDetailView: View {
    private var credentialsManager: AICredentialsManager { AICredentialsManager.shared }

    @State private var apiKeyInput = ""
    @State private var showKey = false
    @State private var saveError: String?
    @State private var showDeleteConfirmation = false

    var body: some View {
        List {
            apiKeySection

            if credentialsManager.hasAnthropicAPIKey {
                modelsSection
                deleteSection
            }
        }
        .themedList()
        .navigationTitle("Anthropic")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Delete API Key", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                try? credentialsManager.deleteAnthropicAPIKey()
                apiKeyInput = ""
            }
        } message: {
            Text("This will remove your Anthropic API key. You'll need to enter it again to use Claude models.")
        }
    }

    // MARK: - Sections

    private var apiKeySection: some View {
        Section {
            HStack {
                if showKey {
                    TextField("sk-ant-...", text: $apiKeyInput)
                        .textContentType(.password)
                        .autocapitalization(.none)
                        .autocorrectionDisabled()
                } else {
                    SecureField("sk-ant-...", text: $apiKeyInput)
                        .textContentType(.password)
                }

                Button(action: { showKey.toggle() }) {
                    Image(systemName: showKey ? "eye.slash" : "eye")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .themedRow()

            if let error = saveError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .themedRow()
            }

            if !apiKeyInput.isEmpty {
                Button("Save API Key") {
                    saveAPIKey()
                }
                .themedRow()
            }

            if credentialsManager.hasAnthropicAPIKey && apiKeyInput.isEmpty {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text("API key saved in Keychain")
                        .foregroundColor(.secondary)
                }
                .font(.caption)
                .themedRow()
            }
        } header: {
            Text("API Key")
        } footer: {
            Text("Get your API key from platform.claude.com. Supports Claude models with adaptive thinking.")
        }
    }

    private var modelsSection: some View {
        Section("Available Models") {
            ForEach(AIProviderModel.anthropicModels) { model in
                ModelRow(model: model)
                    .themedRow()
            }
        }
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                HStack {
                    Spacer()
                    Text("Delete API Key")
                    Spacer()
                }
            }
            .themedRow()
        }
    }

    // MARK: - Actions

    private func saveAPIKey() {
        saveError = nil

        guard !apiKeyInput.isEmpty else {
            saveError = "API key cannot be empty"
            return
        }

        guard apiKeyInput.hasPrefix("sk-ant-") else {
            saveError = "Invalid API key format (should start with sk-ant-)"
            return
        }

        do {
            try credentialsManager.saveAnthropicAPIKey(apiKeyInput)
            apiKeyInput = ""
        } catch {
            saveError = error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack {
        AnthropicProviderDetailView()
    }
}
#endif
