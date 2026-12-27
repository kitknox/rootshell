import LocalAuthentication
import SwiftUI

/// Sheet for answering a credential request from a remote host. The
/// single `.password` field lets the OS password manager (e.g.
/// 1Password) fill it. Mirrors ``KeyboardInteractivePromptView``.
struct RemoteAskpassPromptView: View {
    let request: RemoteAskpassRequest
    let isPending: () -> Bool
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var secret = ""
    @State private var hasSaved = false
    @State private var canSave = false
    @State private var savesPassword = false
    @State private var unlock: LAContext?
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool
    @State private var operation: Task<Void, Never>?
    @State private var lookupError: String?
    @State private var lookupAttempt = 0
    @State private var checking = true

    private let passwords = RemoteAskpassPasswordList.shared

    private var saved: RemoteAskpassSavedPassword {
        RemoteAskpassSavedPassword(
            host: request.remoteHost, port: request.remotePort, user: request.remoteUser,
            prompt: request.prompt, jumpChain: request.jumpChain
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image(systemName: "key.horizontal")
                            .foregroundColor(.secondary)
                        VStack(alignment: .leading) {
                            Text(request.sessionName)
                                .font(.headline)
                            Text(saved.connection)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .themedRow()
                } header: {
                    Text("Connection")
                }

                if !request.command.isEmpty {
                    Section {
                        Text(request.command)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .themedRow()
                    } header: {
                        Text("Command")
                    } footer: {
                        Text("Reported by the server.")
                    }
                }

                if checking {
                    ProgressView()
                        .themedRow()
                } else if let lookupError {
                    Section {
                        Button("Retry") {
                            checking = true
                            lookupAttempt += 1
                        }
                        .themedRow()
                    } footer: {
                        Text("Couldn’t check for a saved password. You can still send a password without saving it. \(lookupError)")
                    }
                } else if hasSaved {
                    Section {
                        Button(action: sendSaved) {
                            Label("Send Saved Password", systemImage: "lock.open")
                        }
                        .themedRow()
                        Button(role: .destructive, action: forgetSaved) {
                            Label("Forget Saved Password", systemImage: "trash")
                        }
                        .themedRow()
                    } footer: {
                        Text("Asks for Face ID, Touch ID, or your passcode, then sends it.")
                    }
                }

                Section {
                    SecureField("Password", text: $secret)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isFocused)
                        .submitLabel(.send)
                        .onSubmit(submit)
                        .background { usernameAnchor }
                        .themedRow()
                    if canSave, !checking, lookupError == nil {
                        Toggle(isOn: $savesPassword) {
                            if hasSaved {
                                Text("Replace Saved Password")
                            } else {
                                Text("Save Password")
                            }
                        }
                        .themedRow()
                    }
                } header: {
                    Text(request.prompt.isEmpty ? "Password" : request.prompt)
                } footer: {
                    if canSave, savesPassword {
                        Text("The value is sent only to the program that asked for it. It is saved on this device, for this prompt on this connection.")
                    } else {
                        Text("The value is sent only to the program that asked for it.")
                    }
                }
            }
            .themedList()
            .disabled(operation != nil)
            .navigationTitle("Credential Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel") { finish(nil) }
                        .disabled(operation != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Send", action: submit)
                        .disabled(secret.isEmpty || checking || operation != nil)
                        .fontWeight(.semibold)
                }
            }
            .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onDisappear {
                operation?.cancel()
                unlock?.invalidate()
            }
            .onChange(of: scenePhase) { _, phase in
                // Defer a background request until unlock. Do not reset a
                // successful lookup or the user's toggle after authentication.
                if phase == .active, operation == nil, checking || lookupError != nil {
                    checking = true
                    lookupAttempt += 1
                }
            }
            .task(id: lookupAttempt) {
                guard scenePhase == .active else { return }
                canSave = await passwords.store.isAvailable()
                await refreshSaved()
                guard !Task.isCancelled else { return }
                checking = false
                // Don't opt a password typed during a failed lookup into storage.
                savesPassword = hasSaved && secret.isEmpty && lookupError == nil
                guard !hasSaved, lookupError == nil else { return }
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { isFocused = true }
            }
        }
        .presentationDragIndicator(.visible)
    }

    /// Invisible username field so AutoFill treats this as a login form.
    /// See ``KeyboardInteractivePromptView``.
    @ViewBuilder
    private var usernameAnchor: some View {
        if !request.remoteUser.isEmpty {
            TextField("", text: .constant(request.remoteUser))
                .textContentType(.username)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    private func submit() {
        guard !secret.isEmpty, !checking, operation == nil, isPending() else { return }
        guard canSave, savesPassword, lookupError == nil else {
            finish(secret)
            return
        }
        if hasSaved {
            let reason = String(localized: "Replace the saved password for \(saved.connection)")
            authenticate(reason: reason, replacing: true) { [secret] context in
                try await passwords.store.replace(secret, for: saved, context: context)
                return secret
            }
        } else {
            operation = Task { [secret] in
                defer { operation = nil }
                do {
                    try await passwords.create(secret, for: saved)
                    if !Task.isCancelled { finish(secret) }
                } catch {
                    await saveFailed(error)
                }
            }
        }
    }

    private func saveFailed(_ error: Error) async {
        guard !Task.isCancelled else { return }
        savesPassword = false
        await refreshSaved()
        errorMessage = String(localized: "Couldn’t save the password. Tap Send again to send without saving. \(error.localizedDescription)")
    }

    private func sendSaved() {
        let reason = String(localized: "Send the saved password to \(saved.connection)")
        authenticate(reason: reason, replacing: false) { context in
            try await passwords.store.load(saved, context: context)
        }
    }

    private func authenticate(
        reason: String, replacing: Bool,
        action: @escaping @MainActor (LAContext) async throws -> String
    ) {
        guard operation == nil, isPending() else { return }
        let context = LAContext()
        unlock = context
        operation = Task {
            defer {
                context.invalidate()
                unlock = nil
                operation = nil
            }
            do {
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason),
                      !Task.isCancelled, isPending() else { return }
                let password = try await action(context)
                if !Task.isCancelled { finish(password) }
            } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
                // Leave the request and any typed password intact.
            } catch {
                guard !Task.isCancelled else { return }
                if replacing {
                    await saveFailed(error)
                } else {
                    await refreshSaved()
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func forgetSaved() {
        guard operation == nil, isPending() else { return }
        operation = Task {
            defer { operation = nil }
            do {
                try await passwords.delete(saved)
                hasSaved = false
                savesPassword = false
            } catch {
                errorMessage = error.localizedDescription
                await refreshSaved()
            }
        }
    }

    private func refreshSaved() async {
        do {
            let exists = try await passwords.store.exists(saved)
            guard !Task.isCancelled else { return }
            hasSaved = exists
            lookupError = nil
            if !hasSaved { savesPassword = false }
        } catch {
            guard !Task.isCancelled else { return }
            lookupError = error.localizedDescription
            savesPassword = false
        }
    }

    private func finish(_ value: String?) {
        secret = ""
        if let value {
            onSubmit(value)
        } else {
            onCancel()
        }
    }
}
