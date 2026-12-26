import LocalAuthentication
import SwiftUI

/// Sheet for answering a credential request from a remote host. The
/// single `.password` field lets the OS password manager (e.g.
/// 1Password) fill it. Mirrors ``KeyboardInteractivePromptView``.
struct RemoteAskpassPromptView: View {
    let request: RemoteAskpassRequest
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var secret = ""
    @State private var hasSaved = false
    @State private var canSave = false
    @State private var savesPassword = false
    @State private var unlock: LAContext?
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    private let accessGroup = AppIdentifiers.keychainAccessGroup

    private var saved: RemoteAskpassSavedPassword {
        RemoteAskpassSavedPassword(
            host: request.remoteHost, port: request.remotePort, user: request.remoteUser, prompt: request.prompt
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
                            Text(request.remoteHost)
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

                if hasSaved {
                    Section {
                        Button(action: sendSaved) {
                            Label("Send Saved Password", systemImage: "lock.open")
                        }
                        .disabled(unlock != nil)
                        .themedRow()
                        Button(role: .destructive, action: forgetSaved) {
                            Label("Forget Saved Password", systemImage: "trash")
                        }
                        .disabled(unlock != nil)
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
                    if canSave {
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
            .navigationTitle("Credential Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel") { finish(nil) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Send", action: submit)
                        .disabled(secret.isEmpty)
                        .fontWeight(.semibold)
                }
            }
            .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onDisappear { unlock?.invalidate() }
            .onAppear {
                canSave = RemoteAskpassSavedPassword.isAvailable
                refreshSaved()
                // Typing over a saved password usually means that it is out of date.
                savesPassword = hasSaved
                // The keyboard would cover the saved password's buttons.
                guard !hasSaved else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    isFocused = true
                }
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
        guard !secret.isEmpty else { return }
        if canSave, savesPassword {
            do {
                try saved.save(secret, accessGroup: accessGroup)
            } catch {
                // Send again goes through without saving.
                savesPassword = false
                refreshSaved()
                errorMessage = error.localizedDescription
                return
            }
        }
        finish(secret)
    }

    private func sendSaved() {
        let context = LAContext()
        let reason = String(localized: "Send the saved password to \(request.remoteHost)")
        unlock = context
        Task {
            defer { unlock = nil }
            do {
                // The Keychain checks again, and accepts this context without a
                // second prompt. Asking here covers a Keychain that does not
                // enforce access control, such as the simulator's.
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { return }
                let password = try await Task.detached { [saved, accessGroup] in
                    try saved.load(accessGroup: accessGroup, context: context)
                }.value
                finish(password)
            } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
                // Back to the sheet, where the password can be typed.
            } catch {
                refreshSaved()
                errorMessage = error.localizedDescription
            }
        }
    }

    private func forgetSaved() {
        do {
            try saved.delete(accessGroup: accessGroup)
            savesPassword = false
        } catch {
            errorMessage = error.localizedDescription
        }
        refreshSaved()
    }

    private func refreshSaved() {
        hasSaved = saved.exists(accessGroup: accessGroup)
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
