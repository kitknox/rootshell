//
//  YubiKeyPINChangeView.swift
//  rootshell
//
//  PIN change form for YubiKey PIV
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// Modal view for changing YubiKey PIV PIN
struct YubiKeyPINChangeView: View {
    let onSubmit: (String, String) -> Void  // (oldPIN, newPIN)
    let onCancel: () -> Void

    @State private var oldPIN = ""
    @State private var newPIN = ""
    @State private var confirmPIN = ""
    @State private var showMismatchError = false
    @State private var showLengthError = false

    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case oldPIN
        case newPIN
        case confirmPIN
    }

    private var isValid: Bool {
        oldPIN.count >= 6 &&
        newPIN.count >= 6 && newPIN.count <= 8 &&
        confirmPIN == newPIN &&
        oldPIN != newPIN
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Header
                    VStack(spacing: 12) {
                        Image(systemName: "lock.rotation")
                            .font(.system(size: 42, weight: .medium))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)

                        Text("Change YubiKey PIN")
                            .font(.headline)

                        Text("Enter your current PIN and choose a new one")
                            .font(.subheadline)
                            .themedForeground(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 20)

                    // PIN fields
                    VStack(spacing: 16) {
                        // Old PIN
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Current PIN")
                                .font(.caption)
                                .themedForeground(.secondary)

                            SecureField("Enter current PIN", text: $oldPIN)
                                .textContentType(.password)
                                .keyboardType(.asciiCapable)
                                .focused($focusedField, equals: .oldPIN)
                                .securityKeyPINStyle(focused: focusedField == .oldPIN)
                                .submitLabel(.next)
                                .onSubmit {
                                    focusedField = .newPIN
                                }
                        }

                        // New PIN
                        VStack(alignment: .leading, spacing: 8) {
                            Text("New PIN")
                                .font(.caption)
                                .themedForeground(.secondary)

                            SecureField("Enter new PIN", text: $newPIN)
                                .textContentType(.newPassword)
                                .keyboardType(.asciiCapable)
                                .focused($focusedField, equals: .newPIN)
                                .securityKeyPINStyle(focused: focusedField == .newPIN)
                                .submitLabel(.next)
                                .onChange(of: newPIN) { _, _ in
                                    showMismatchError = false
                                    showLengthError = false
                                }
                                .onSubmit {
                                    focusedField = .confirmPIN
                                }
                        }

                        // Confirm New PIN
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Confirm New PIN")
                                .font(.caption)
                                .themedForeground(.secondary)

                            SecureField("Re-enter new PIN", text: $confirmPIN)
                                .textContentType(.newPassword)
                                .keyboardType(.asciiCapable)
                                .focused($focusedField, equals: .confirmPIN)
                                .securityKeyPINStyle(focused: focusedField == .confirmPIN)
                                .submitLabel(.go)
                                .onChange(of: confirmPIN) { _, _ in
                                    showMismatchError = false
                                }
                                .onSubmit {
                                    validateAndSubmit()
                                }
                        }

                        // Error messages
                        if showMismatchError {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .themedForeground(.red)
                                Text("New PINs do not match")
                                    .font(.caption)
                                    .themedForeground(.red)
                            }
                        }

                        if showLengthError {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .themedForeground(.red)
                                Text("PIN must be 6-8 characters")
                                    .font(.caption)
                                    .themedForeground(.red)
                            }
                        }

                        if oldPIN == newPIN && !newPIN.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .themedForeground(.orange)
                                Text("New PIN must be different from current PIN")
                                    .font(.caption)
                                    .themedForeground(.orange)
                            }
                        }
                    }
                    .padding(.horizontal)

                    // Requirements
                    VStack(alignment: .leading, spacing: 8) {
                        Text("PIN Requirements")
                            .font(.caption)
                            .fontWeight(.medium)
                            .themedForeground(.secondary)

                        VStack(alignment: .leading, spacing: 4) {
                            requirementRow("6-8 characters", met: newPIN.count >= 6 && newPIN.count <= 8)
                            requirementRow("Different from current", met: !newPIN.isEmpty && oldPIN != newPIN)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .themedSurface(Color(uiColor: .tertiarySystemBackground))
                    .background(Color(uiColor: .tertiarySystemBackground))
                    .cornerRadius(12)
                    .padding(.horizontal)

                    // Buttons
                    VStack(spacing: 12) {
                        Button {
                            validateAndSubmit()
                        } label: {
                            Text("Change PIN")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!isValid)

                        Button("Cancel", role: .cancel, action: onCancel)
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 20)
                }
                .frame(maxWidth: 360)
                .frame(maxWidth: .infinity)
            }
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .themedList()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        onCancel()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onAppear {
                focusedField = .oldPIN
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled()
    }

    private func requirementRow(_ text: String, met: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: met ? "checkmark.circle.fill" : "circle")
                .themedForeground(met ? .green : .secondary)
                .font(.caption)
            Text(text)
                .font(.caption)
                .themedForeground(met ? .primary : .secondary)
        }
    }

    private func validateAndSubmit() {
        // Validate PIN length
        guard newPIN.count >= 6 && newPIN.count <= 8 else {
            showLengthError = true
            return
        }

        // Validate PINs match
        guard newPIN == confirmPIN else {
            showMismatchError = true
            return
        }

        // Validate different from old
        guard oldPIN != newPIN else {
            return
        }

        onSubmit(oldPIN, newPIN)
    }
}

#Preview {
    YubiKeyPINChangeView(
        onSubmit: { _, _ in },
        onCancel: {}
    )
}
