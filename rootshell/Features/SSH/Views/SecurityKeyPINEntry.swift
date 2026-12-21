import SwiftUI

/// PIV uses a native sheet and FIDO2 keeps its card on screen through touch.
struct SecurityKeyPINEntry: View {
    enum Purpose {
        case piv(slot: String, attemptsRemaining: Int?)
        case fido2(fingerprint: String, useBiometrics: () -> Void)
    }

    let purpose: Purpose
    var signingRoles: YubiKeyAlgorithm.SigningRoles? = nil
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var pin = ""
    @FocusState private var focused: Bool

    private var isPIV: Bool {
        if case .piv = purpose { return true }
        return false
    }

    private var isBlocked: Bool {
        if case .piv(_, let attempts?) = purpose { return attempts <= 0 }
        return false
    }

    private var canSubmit: Bool {
        guard isPIV else { return !pin.isEmpty }
        return !isBlocked && PIVPIN.isValid(pin)
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "key.viewfinder")
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            switch purpose {
            case .piv(let slot, _):
                Text("Unlock YubiKey").font(.headline)
                Text(slot).font(.subheadline).themedForeground(.secondary)
                if let signingRoles {
                    HybridSigningView(roles: signingRoles)
                }
            case .fido2(let fingerprint, _):
                Text("Sign with Security Key").font(.headline)
                Text("SHA256:\(fingerprint)")
                    .font(.caption.monospaced()).themedForeground(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !isBlocked {
                pinField
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit(submitPIN)
                    .securityKeyPINStyle(focused: focused)
            }

            if case .piv(_, let attempts) = purpose {
                if let attempts {
                    attemptsWarning(attempts)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !isBlocked {
                    Text("PIN must be 6-8 characters")
                        .font(.caption)
                        .themedForeground(pin.utf8.count > 8 ? Color.orange : .secondary)
                }
            }

            if !isBlocked {
                Button(action: submitPIN) {
                    Group {
                        if isPIV { Text("Unlock") } else { Text("Sign with PIN") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }

            if case .fido2(_, let useBiometrics) = purpose {
                Button("Use Key Biometrics") {
                    clearPIN()
                    useBiometrics()
                }
            }
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
        }
        .multilineTextAlignment(.center)
        .task { focused = !isBlocked }
        .onDisappear { clearPIN() }
        .accessibilityAction(.escape, cancel)
    }

    @ViewBuilder
    private var pinField: some View {
        if isPIV {
            SecureField("PIV PIN", text: $pin)
                .textContentType(.password)
                .keyboardType(.asciiCapable)
        } else {
            SecureField("FIDO2 PIN", text: $pin)
        }
    }

    @ViewBuilder
    private func attemptsWarning(_ attempts: Int) -> some View {
        if attempts <= 0 {
            Label("PIN is blocked. Use PUK to reset.", systemImage: "exclamationmark.triangle.fill")
                .themedForeground(.red)
        } else if attempts == 1 {
            Label("Last attempt! PIN will be blocked if incorrect.", systemImage: "exclamationmark.triangle.fill")
                .themedForeground(.red)
        } else {
            Label("\(attempts) attempts remaining", systemImage: attempts <= 3 ? "exclamationmark.circle.fill" : "info.circle.fill")
                .themedForeground(attempts <= 3 ? Color.orange : .secondary)
        }
    }

    private func submitPIN() {
        guard canSubmit else { return }
        let submitted = pin
        clearPIN()
        onSubmit(submitted)
    }

    private func clearPIN() {
        pin = ""
        focused = false
    }

    private func cancel() {
        clearPIN()
        onCancel()
    }
}

extension View {
    func securityKeyPINStyle(focused: Bool) -> some View {
        textFieldStyle(.plain)
            .focusEffectDisabled()
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 40)
            .background(.quaternary, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(focused ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary.opacity(0.35)),
                                  lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}
