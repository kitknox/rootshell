import SwiftUI

/// The key being asked for, over the title and details of a PIN screen.
struct SecurityKeyHeader<Detail: View>: View {
    let title: Text
    var shape = SecurityKeyShape.generic
    /// Shake the key instead of turning it, for a wrong PIN.
    var refuses = false
    /// Draw the key small, where there is more below it than usual.
    var compact = false
    @ViewBuilder let detail: Detail

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        VStack(spacing: 8) {
            // Little height is left above a landscape phone's keyboard.
            SecurityKeyTurntable(shape: shape, scale: verticalSizeClass == .compact ? 20 : compact ? 26 : 42, refuses: refuses)
            title
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            detail
                .font(.subheadline)
                .themedForeground(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// PIV uses a native sheet and FIDO2 keeps its card on screen through touch.
struct SecurityKeyPINEntry: View {
    enum Purpose {
        case piv(YubiKeyPINRequest)
        case fido2(fingerprint: String, keyName: String?, details: SecurityKeyDetails, useBiometrics: () -> Void)
    }

    let purpose: Purpose
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var pin = ""
    @State private var rejected = false
    @FocusState private var focused: Bool

    private var pivRequest: YubiKeyPINRequest? {
        if case .piv(let request) = purpose { return request }
        return nil
    }

    private var isTooLong: Bool { pivRequest != nil && pin.utf8.count > 8 }

    private var canSubmit: Bool {
        pivRequest == nil ? !pin.isEmpty : PIVPIN.isValid(pin)
    }

    var body: some View {
        // Hybrid keys list both signers, and the buttons must still clear the
        // keyboard on the Duo's outer display.
        let isHybrid = pivRequest?.signingRoles != nil
        VStack(spacing: isHybrid ? 12 : 16) {
            switch purpose {
            case .piv(let request):
                SecurityKeyHeader(
                    // A YubiKey has a PIV and a FIDO2 PIN, so say which one this is.
                    title: request.attemptsRemaining == nil ? Text("Enter PIV PIN") : Text("Incorrect PIV PIN"),
                    shape: request.formFactor.keyShape,
                    refuses: request.attemptsRemaining != nil,
                    compact: isHybrid
                ) {
                    identity(request.formFactor.displayName, request.keyName)
                    chips([.slot(request.slot), .serial(request.serial)])
                }
                if let signingRoles = request.signingRoles {
                    HybridSigningView(roles: signingRoles)
                }
            case .fido2(let fingerprint, let keyName, let details, _):
                SecurityKeyHeader(title: Text("Enter FIDO2 PIN"), shape: details.formFactor.keyShape) {
                    identity(details.name, keyName)
                    if keyName == nil {
                        Text("SHA256:\(fingerprint)").font(.caption.monospaced())
                    }
                    if let serial = details.serial { chips([.serial(serial)]) }
                }
            }

            VStack(spacing: 8) {
                pinField
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit(submitPIN)
                    .securityKeyPINStyle(focused: focused, isInvalid: isTooLong)
                if pivRequest != nil {
                    pinStatus
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 12) {
                Button(role: .cancel, action: cancel) {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)

                Button(action: submitPIN) {
                    (pivRequest != nil ? Text("Unlock") : Text("Sign"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            #if !targetEnvironment(macCatalyst)
            .controlSize(.large)
            #endif

            if case .fido2(_, _, let details, let useBiometrics) = purpose, details.verifiesUser {
                Button("Use Key Biometrics") {
                    clearPIN()
                    useBiometrics()
                }
            }
        }
        .multilineTextAlignment(.center)
        .task {
            focused = true
            rejected = pivRequest?.attemptsRemaining != nil
        }
        .sensoryFeedback(.error, trigger: rejected) { _, rejected in rejected }
        .onDisappear { clearPIN() }
        .accessibilityAction(.escape, cancel)
    }

    /// "YubiKey 5C Nano · Work laptop", with whichever halves are known.
    @ViewBuilder
    private func identity(_ device: String?, _ key: String?) -> some View {
        let known = [device, key].compactMap { $0 }
        if !known.isEmpty { Text(verbatim: known.joined(separator: " · ")) }
    }

    /// A chip is one unbroken line, so stop growing before it outgrows the sheet.
    private func chips(_ chips: [KeyStatusChip]) -> some View {
        let chips = ForEach(chips, id: \.title) { $0 }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }
            VStack(spacing: 6) { chips }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder
    private var pinField: some View {
        if pivRequest != nil {
            SecureField("PIV PIN", text: $pin)
                .keyboardType(.asciiCapable)
        } else {
            SecureField("FIDO2 PIN", text: $pin)
        }
    }

    /// One line, whichever matters most. It keeps its place when there is
    /// nothing left to say, so the sheet doesn't resize while typing.
    @ViewBuilder
    private var pinStatus: some View {
        if !isTooLong, let attempts = pivRequest?.attemptsRemaining {
            Label(
                attempts == 1
                    ? String(localized: "Last attempt! PIN will be blocked if incorrect.")
                    : String(localized: "\(attempts) attempts remaining"),
                systemImage: attempts == 1 ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill"
            )
            .themedForeground(attempts == 1 ? Color.red : .orange)
        } else {
            Text("PIN must be 6-8 characters")
                .themedForeground(isTooLong ? Color.orange : .secondary)
                .opacity(canSubmit ? 0 : 1)
                .accessibilityHidden(canSubmit)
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
    /// Keeps saved passwords off a PIN. UIKit takes any other secure field for a
    /// password, untagged or not.
    func securityKeyPINContent() -> some View {
        textContentType(.oneTimeCode)
    }

    func securityKeyPINStyle(focused: Bool, isInvalid: Bool = false) -> some View {
        textFieldStyle(.plain)
            .securityKeyPINContent()
            .focusEffectDisabled()
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(.quaternary, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(isInvalid ? AnyShapeStyle(.orange)
                                      : focused ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary.opacity(0.35)),
                                  lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}
