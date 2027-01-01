//
//  SSHKeyGenerateView.swift
//  rootshell
//
//  UI for generating new SSH keys in-app. Presents the choice between
//  software keys (ECDSA / Ed25519 / RSA, whose private bytes live in the
//  Keychain) and a hardware-protected Secure Enclave key (whose
//  private key is generated in and never leaves the enclave).
//

import LocalAuthentication
import SwiftUI
import os.log

/// What the user is generating: a software key (one of the standard
/// algorithms) or a hardware-protected Secure Enclave key.
private enum KeyProtectionSelection: Hashable {
    case software(GenerateKeyType)
    case secureEnclave(SecureEnclaveKeyKind)

    var isSecureEnclave: Bool {
        secureEnclaveKind != nil
    }

    var secureEnclaveKind: SecureEnclaveKeyKind? {
        if case .secureEnclave(let kind) = self { return kind }
        return nil
    }

    var softwareType: GenerateKeyType? {
        if case .software(let type) = self { return type }
        return nil
    }
}

struct SSHKeyGenerateView: View {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SSHKeyGenerate")
    @Environment(\.dismiss) var dismiss
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @StateObject private var sshKeyManager = SSHKeyManager.shared

    @State private var keyName = ""
    @State private var showingError = false
    @State private var errorMessage = ""
    @State private var isGenerating = false
    @State private var selection: KeyProtectionSelection = .software(.default)
    @State private var generationTask: Task<Void, Never>?

    // Security options
    @State private var showSecurityOptions = false
    @State private var storageLevel: KeyStorageLevel = .backupOnly
    @State private var authRequirement: KeyAuthRequirement = .none
    /// Secure Enclave only: a biometric check per signature, no passcode.
    @State private var biometricsOnly = false

    // Result sheet shown after a Secure Enclave key is created (its public
    // key / authorized_keys line is the only exportable artifact).
    @State private var generatedSecureEnclaveKey: SSHKey?

    private let secureEnclaveAvailable = SSHKeyManager.isSecureEnclaveAvailable

    var body: some View {
        Form {
                // Key name input
                Section {
                    TextField("Key Name", text: $keyName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .themedRow()
                } header: {
                    Text("Name")
                } footer: {
                    Text("A friendly name for this key (e.g., 'Work Server', 'GitHub')")
                }

                // Key type picker. NavigationLink + custom selection list
                // (grouped into Hardware-Protected vs Software) instead of a
                // menu picker so the trigger row stays compact and the
                // security distinction is legible.
                Section {
                    NavigationLink {
                        SSHKeyTypeSelectionList(
                            selection: $selection,
                            secureEnclaveAvailable: secureEnclaveAvailable
                        )
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: selectionGlyph)
                            Text("Key Type")
                            Spacer()
                            Text(selectionShortLabel)
                                .themedForeground(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .themedRow()
                } footer: {
                    Text(selectionFooter)
                }

                // Storage is fixed for an enclave key, so authentication is its
                // only option. Software keys choose both.
                if selection.isSecureEnclave {
                    enclaveAuthenticationSection
                } else {
                    Section {
                        DisclosureGroup("Security Options", isExpanded: $showSecurityOptions) {
                            // Keep the divider inside one content row instead of a separate Form row.
                            VStack(alignment: .leading, spacing: 12) {
                                // Storage level
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Key Storage")
                                        .font(.subheadline.bold())

                                    Picker("Key Storage", selection: $storageLevel) {
                                        ForEach(KeyStorageLevel.allCases, id: \.self) { level in
                                            Label(level.displayName, systemImage: level.iconName)
                                                .tag(level)
                                        }
                                    }
                                    .pickerStyle(.menu)

                                    Text(storageLevel.description)
                                        .font(.caption)
                                        .themedForeground(.secondary)
                                }
                                .padding(.vertical, 4)

                                Divider()

                                // Auth requirement picker
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Require Authentication")
                                        .font(.subheadline.bold())

                                    Picker("Authentication", selection: $authRequirement) {
                                        ForEach(KeyAuthRequirement.allCases, id: \.self) { req in
                                            Label(req.displayName, systemImage: req.iconName)
                                                .tag(req)
                                        }
                                    }
                                    .pickerStyle(.menu)

                                    Text(authRequirement.description)
                                        .font(.caption)
                                        .themedForeground(.secondary)

                                    if authRequirement != .none {
                                        HStack {
                                            Image(systemName: SSHKeyAuthManager.shared.biometricIconName)
                                                .foregroundStyle(.tint)
                                            Text("Uses \(SSHKeyAuthManager.shared.biometricTypeName) or device passcode")
                                                .font(.caption)
                                                .themedForeground(.secondary)
                                        }

                                        if storageLevel == .iCloudSync {
                                            Text(KeyAuthRequirement.iCloudAuthenticationAdvisory)
                                                .font(.caption)
                                                .themedForeground(.secondary)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .themedRow()
                    } footer: {
                        if !showSecurityOptions {
                            Text("Tap to configure storage and authentication options")
                        }
                    }
                }

                // Security recommendation for software keys with no auth.
                if !selection.isSecureEnclave && authRequirement == .none {
                    Section {
                        HStack {
                            Image(systemName: "lightbulb.fill")
                                .themedForeground(.yellow)
                            Text("Consider enabling authentication in Security Options for additional protection of your private key.")
                                .font(.caption)
                                .themedForeground(.secondary)
                        }
                        .themedRow()
                    }
                }

                // Generate button
                Section {
                    Button(action: generateKey) {
                        HStack {
                            Spacer()
                            if isGenerating {
                                ProgressView()
                                    .padding(.trailing, 8)
                            }
                            Text(isGenerating ? String(localized: "Generating...", comment: "SSH key generation: in progress") : String(localized: "Generate Key", comment: "SSH key generation: button"))
                            Spacer()
                        }
                    }
                    .disabled(!canGenerate || isGenerating)
                    .themedRow()
                }

                // RSA-specific generation-time warning
                if let generationTimeNote = selection.softwareType?.generationTimeNote {
                    Section {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "clock.fill")
                                .themedForeground(.orange)
                            Text(generationTimeNote)
                                .font(.caption)
                                .themedForeground(.secondary)
                        }
                        .themedRow()
                    }
                }
            }
            // Lock every form input while a generation/import is in flight so
            // the snapshot we took at the top of `generateKey()` always
            // matches what the user sees on screen. Back navigation remains
            // available outside the form.
            .disabled(isGenerating)
            .themedList()
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .navigationTitle("Generate SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear {
                // A late RSA key-generation result must not be imported after
                // the user has navigated back from this view.
                generationTask?.cancel()
            }
            .onChange(of: selection) { oldValue, newValue in
                // Changing only the enclave algorithm keeps the chosen protection.
                if oldValue.isSecureEnclave, newValue.isSecureEnclave { return }
                biometricsOnly = false
                // Secure Enclave keys are device-only; pick the agreed
                // "Once Per Session" default. Switching back to software
                // restores the software defaults.
                if newValue.isSecureEnclave {
                    storageLevel = .deviceOnly
                    authRequirement = .perSession
                } else {
                    storageLevel = .backupOnly
                    authRequirement = .none
                }
            }
            .alert("Generation Error", isPresented: $showingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage)
            }
            .sheet(item: $generatedSecureEnclaveKey) { key in
                GeneratedSecureEnclaveKeyResultView(key: key) {
                    generatedSecureEnclaveKey = nil
                    dismiss()
                }
                .themedSubSheet(sheetThemeColors)
            }
    }

    // MARK: - Secure Enclave Authentication

    private var enclaveAuthenticationSection: some View {
        let biometrics = SSHKeyAuthManager.shared.biometricTypeName
        return Section {
            Picker("Require Authentication", selection: authChoice) {
                ForEach(KeyAuthRequirement.allCases, id: \.self) { req in
                    Text(req.displayName).tag(AuthChoice.requirement(req))
                }
                if offersBiometricsOnly {
                    Text("\(biometrics) Only").tag(AuthChoice.biometricsOnly)
                }
            }
            .pickerStyle(.menu)
            .themedRow()

            if biometricsOnly {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .themedForeground(.orange)
                    Text(enrollmentWarning)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .themedRow()
            }
        } footer: {
            if biometricsOnly {
                Text("Every signature needs a new \(biometrics) check. The passcode is never accepted, so nothing is signed if the check is cancelled, fails, or is locked out.")
            } else if authRequirement == .none {
                Text(authRequirement.description)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(authRequirement.description)
                    Text("Uses \(biometrics) or device passcode")
                }
            }
        }
    }

    private var enrollmentWarning: String {
        switch SSHKeyAuthManager.shared.biometricType {
        case .touchID:
            return String(localized: "Adding or removing a fingerprint, or turning off the passcode, permanently disables this key. Keep another way to sign in.", comment: "Warning before creating a Touch ID only SSH key")
        case .faceID:
            return String(localized: "Resetting Face ID, adding an alternate appearance, or turning off the passcode permanently disables this key. Keep another way to sign in.", comment: "Warning before creating a Face ID only SSH key")
        default:
            return String(localized: "Changing the enrolled biometrics, or turning off the passcode, permanently disables this key. Keep another way to sign in.", comment: "Warning before creating a biometrics-only SSH key")
        }
    }

    // MARK: - Computed Properties

    private enum AuthChoice: Hashable {
        case requirement(KeyAuthRequirement)
        case biometricsOnly
    }

    private var authChoice: Binding<AuthChoice> {
        Binding {
            biometricsOnly ? .biometricsOnly : .requirement(authRequirement)
        } set: { choice in
            switch choice {
            case .requirement(let requirement):
                biometricsOnly = false
                authRequirement = requirement
            case .biometricsOnly:
                biometricsOnly = true
                authRequirement = .perUse
            }
        }
    }

    private var offersBiometricsOnly: Bool {
        selection.isSecureEnclave && SSHKeyAuthManager.shared.biometricType != .none
    }

    private var canGenerate: Bool {
        !keyName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var selectionGlyph: String {
        switch selection {
        case .secureEnclave:
            return "lock.shield.fill"
        case .software(let type) where type.isExperimental:
            return "flask.fill"
        case .software(.mldsa44Ed25519), .software(.mldsa87P384):
            return "shield.lefthalf.filled"
        case .software:
            return "key.fill"
        }
    }

    private var selectionShortLabel: String {
        switch selection {
        case .software(let type): return type.shortDisplayName
        case .secureEnclave(.p256): return String(localized: "Secure Enclave P-256", comment: "SSH key generation: Secure Enclave option short label")
        case .secureEnclave(.p384): return String(localized: "Secure Enclave P-384", comment: "SSH key generation: Secure Enclave P-384 option short label")
        case .secureEnclave(.mldsa87P384): return String(localized: "Secure Enclave ML-DSA-87 + P-384", comment: "SSH key generation: Secure Enclave ML-DSA-87 + P-384 option short label")
        }
    }

    private var selectionFooter: String {
        switch selection {
        case .software(let type): return type.footerDescription
        case .secureEnclave(.p256):
            return String(localized: "Legacy P-256 key generated inside the Secure Enclave. The private key never leaves this device and cannot be exported, backed up, or synced. Not post-quantum: use P-384 unless a server needs P-256.", comment: "SSH key generation: Secure Enclave footer")
        case .secureEnclave(.p384):
            return String(localized: "P-384 key generated inside the Secure Enclave. The private key never leaves this device and cannot be exported, backed up, or synced. Not post-quantum.", comment: "SSH key generation: Secure Enclave P-384 footer")
        case .secureEnclave(.mldsa87P384):
            return String(localized: "Post-quantum ML-DSA-87 + ECDSA P-384 key generated inside the Secure Enclave. Neither half ever leaves this device, and the key cannot be exported, backed up, or synced. Requires an OpenSSH release newer than 10.6 on the server. Use Secure Enclave P-384 for older servers.", comment: "SSH key generation: Secure Enclave ML-DSA-87 + P-384 footer")
        }
    }

    // MARK: - Actions

    private func generateKey() {
        let trimmedName = keyName.trimmingCharacters(in: .whitespaces)

        switch selection {
        case .secureEnclave(let kind):
            generateSecureEnclaveKey(name: trimmedName, kind: kind, authRequirement: authRequirement, biometricsOnly: biometricsOnly)
        case .software(let keyType):
            generateSoftwareKey(
                name: trimmedName,
                keyType: keyType,
                storageLevel: storageLevel,
                authRequirement: authRequirement
            )
        }
    }

    private func generateSecureEnclaveKey(name: String, kind: SecureEnclaveKeyKind, authRequirement: KeyAuthRequirement, biometricsOnly: Bool) {
        isGenerating = true
        generationTask = Task {
            defer { isGenerating = false }
            do {
                // Enclave key generation does not prompt (the biometric gate
                // is evaluated only when the key is later used to sign), so
                // this returns immediately on the MainActor.
                let key = try sshKeyManager.createSecureEnclaveKey(name: name, kind: kind, authRequirement: authRequirement, biometricsOnly: biometricsOnly)
                Self.logger.info("Generated Secure Enclave key: \(key.name)")
                generatedSecureEnclaveKey = key
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
                Self.logger.error("Secure Enclave key generation failed: \(error.localizedDescription)")
            }
        }
    }

    private func generateSoftwareKey(
        name: String,
        keyType: GenerateKeyType,
        storageLevel: KeyStorageLevel,
        authRequirement: KeyAuthRequirement
    ) {
        isGenerating = true

        generationTask = Task {
            defer { isGenerating = false }

            // Generate off the main actor: RSA takes seconds (up to a
            // minute at 8192 bits) and would freeze the spinner / Cancel
            // button on @MainActor. BoringSSL's keygen is not
            // cancellable, so a mid-generation Cancel waits for RSA to
            // finish, then drops the result via the isCancelled check
            // below without importing the key.
            let generated: GeneratedSSHKey
            do {
                generated = try await Task.detached(priority: .userInitiated) {
                    try SSHKeyGenerator.generate(type: keyType, comment: name)
                }.value
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
                Self.logger.error("SSH key generation failed: \(error.localizedDescription)")
                return
            }

            if Task.isCancelled {
                Self.logger.info("SSH key generation cancelled before import")
                return
            }

            do {
                let importedKey = try sshKeyManager.importKey(
                    name: name,
                    keyString: generated.privateKeyPEM,
                    passphrase: nil,
                    storageLevel: storageLevel,
                    authRequirement: authRequirement
                )
                Self.logger.info("Successfully generated SSH key: \(importedKey.name) (\(importedKey.keyType.displayName))")
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
                Self.logger.error("Failed to import generated SSH key: \(error.localizedDescription)")
            }
        }
    }
}

#Preview {
    SSHKeyGenerateView()
}

/// Grouped key-type chooser: a Hardware-Protected section (Secure Enclave,
/// shown only when available), a Software section (ECDSA / ML-DSA hybrid /
/// RSA / Ed25519), and an Experimental section (pure ML-DSA).
private struct SSHKeyTypeSelectionList: View {
    @Binding var selection: KeyProtectionSelection
    let secureEnclaveAvailable: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if secureEnclaveAvailable {
                Section {
                    secureEnclaveRow(.p384)
                    if SecureEnclaveKeyKind.mldsa87P384.isAvailable {
                        secureEnclaveRow(.mldsa87P384)
                    }
                    secureEnclaveRow(.p256)
                } header: {
                    Text("Hardware-Protected")
                } footer: {
                    Text("Private keys are generated inside the Secure Enclave and never leave this device. They cannot be exported, backed up, or synced.")
                }
            }

            Section {
                ForEach(GenerateKeyType.allCases.filter { $0.isAvailable && !$0.isExperimental }, id: \.self) { type in
                    keyTypeRow(type)
                }
            } header: {
                Text("Software")
            } footer: {
                Text("Software keys are stored encrypted in the Keychain and can be included in backups or synced with iCloud.")
            }

            Section {
                ForEach(GenerateKeyType.allCases.filter { $0.isAvailable && $0.isExperimental }, id: \.self) { type in
                    keyTypeRow(type)
                }
            } header: {
                Text("Post-Quantum (Experimental)")
            } footer: {
                Text("Pure ML-DSA keys are NOT accepted by standard OpenSSH servers today — only experimental builds with ML-DSA support. For post-quantum protection with regular servers, use ML-DSA-44 + Ed25519 from the Software section instead.")
            }
        }
        .themedList()
        .navigationTitle("Key Type")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func secureEnclaveRow(_ kind: SecureEnclaveKeyKind) -> some View {
        let title: String
        let subtitle: String
        switch kind {
        case .p384:
            title = String(localized: "Secure Enclave P-384", comment: "SSH key generation: Secure Enclave P-384 row title")
            subtitle = String(localized: "Classical curve · Widely supported", comment: "SSH key generation: Secure Enclave P-384 row subtitle")
        case .mldsa87P384:
            title = String(localized: "Secure Enclave ML-DSA-87 + P-384", comment: "SSH key generation: Secure Enclave ML-DSA-87 + P-384 row title")
            subtitle = String(localized: "Post-quantum · Requires OpenSSH newer than 10.6", comment: "SSH key generation: Secure Enclave ML-DSA-87 + P-384 row subtitle")
        case .p256:
            title = String(localized: "Secure Enclave P-256", comment: "SSH key generation: Secure Enclave P-256 row title")
            subtitle = String(localized: "Legacy curve · Use P-384 unless required", comment: "SSH key generation: Secure Enclave P-256 row subtitle")
        }

        return optionRow(
            systemImage: "lock.shield.fill",
            title: title,
            subtitle: subtitle,
            isSelected: selection.secureEnclaveKind == kind
        ) {
            selection = .secureEnclave(kind)
            dismiss()
        }
    }

    private func keyTypeRow(_ type: GenerateKeyType) -> some View {
        let systemImage: String
        let iconColor: Color?
        if type.isExperimental {
            systemImage = "flask.fill"
            iconColor = .orange
        } else if type == .mldsa44Ed25519 || type == .mldsa87P384 {
            systemImage = "shield.lefthalf.filled"
            iconColor = nil
        } else {
            systemImage = "key.fill"
            iconColor = nil
        }

        return optionRow(
            systemImage: systemImage,
            iconColor: iconColor,
            title: type.shortDisplayName,
            subtitle: subtitle(for: type),
            isSelected: selection.softwareType == type
        ) {
            selection = .software(type)
            dismiss()
        }
    }

    private func optionRow(
        systemImage: String,
        iconColor: Color? = nil,
        title: String,
        subtitle: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let iconColor {
                    Image(systemName: systemImage)
                        .font(.system(size: 17))
                        .themedForeground(iconColor)
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                } else {
                    SettingsIcon(systemName: systemImage)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .themedForeground(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .themedRow()
    }

    private func subtitle(for type: GenerateKeyType) -> String {
        switch type {
        case .ecdsaP384:
            return String(localized: "Default · CNSA-approved, widely supported", comment: "SSH key generation: ECDSA P-384 row subtitle")
        case .mldsa44Ed25519:
            return String(localized: "Post-quantum hybrid · Recommended for OpenSSH 10.6+", comment: "SSH key generation: ML-DSA-44 + Ed25519 row subtitle")
        case .mldsa87P384:
            return String(localized: "Post-quantum composite · Requires OpenSSH newer than 10.6", comment: "SSH key generation: ML-DSA-87 + ECDSA P-384 row subtitle")
        case .ecdsaP521:
            return String(localized: "CNSA-approved · Widely supported", comment: "SSH key generation: ECDSA P-521 row subtitle")
        case .rsa3072:
            return String(localized: "Broad compatibility with older servers", comment: "SSH key generation: RSA 3072 row subtitle")
        case .rsa4096:
            return String(localized: "Broad compatibility · Slower to generate", comment: "SSH key generation: RSA 4096 row subtitle")
        case .rsa6144, .rsa7680, .rsa8192:
            return String(localized: "Very large key · Slow to generate, limited server support", comment: "SSH key generation: large RSA row subtitle")
        case .ed25519:
            return String(localized: "Legacy · Supported by OpenSSH 6.5+", comment: "SSH key generation: Ed25519 row subtitle")
        case .ecdsaP256:
            return String(localized: "Legacy · Use P-384 unless required", comment: "SSH key generation: ECDSA P-256 row subtitle")
        case .rsa2048:
            return String(localized: "Legacy · Only for older servers that require it", comment: "SSH key generation: RSA 2048 row subtitle")
        case .mldsa44, .mldsa65, .mldsa87:
            return String(localized: "FIPS 204 · Experimental servers only", comment: "SSH key generation: pure ML-DSA row subtitle")
        }
    }
}

/// Result sheet shown after a Secure Enclave key is created. The public key
/// (authorized_keys line) is the only exportable artifact — the private key
/// can never be read.
private struct GeneratedSecureEnclaveKeyResultView: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    let key: SSHKey
    let onDone: () -> Void

    @State private var publicKeyLine: String = ""
    @State private var copied = false

    var body: some View {
        let copyTint: Color = copied ? .green : .blue
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .themedForeground(.green)
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Key created in the Secure Enclave")
                                .font(.subheadline.bold())
                            Text("The private key never leaves this device. Install the public key below on your server to use it.")
                                .font(.caption)
                                .themedForeground(.secondary)
                        }
                    }
                    .themedRow()
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Public Key (authorized_keys)")
                                .font(.caption)
                                .themedForeground(.secondary)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = publicKeyLine
                                copied = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    Text(copied ? String(localized: "Copied", comment: "Copy button state: copied") : String(localized: "Copy", comment: "Copy button"))
                                }
                                .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .tint(sheetThemeColors?.rowLabels?.adjusted(copyTint) ?? copyTint)
                            .disabled(publicKeyLine.isEmpty)
                        }
                        Text(publicKeyLine.isEmpty ? "…" : publicKeyLine)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(nil)
                    }
                    .padding(.vertical, 4)
                    .themedRow()
                } footer: {
                    if key.keyType == .secureEnclaveMLDSA87P384 {
                        Text("Type ssh-mldsa87-p384, a post-quantum key accepted by OpenSSH releases newer than 10.6.")
                    } else if key.keyType == .secureEnclaveP384 {
                        Text("Type ecdsa-sha2-nistp384, a standard key your SSH server already understands.")
                    } else {
                        Text("Type ecdsa-sha2-nistp256 — a standard key your SSH server already understands.")
                    }
                }

                Section("Fingerprint") {
                    Text(key.colonFormattedFingerprint)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(nil)
                        .themedRow()
                }
            }
            .themedList()
            .navigationTitle("Secure Enclave Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Done", action: onDone)
                }
            }
            .task {
                publicKeyLine = (try? SSHPublicKeyFormatter.authorizedKeysLine(for: key, comment: key.name)) ?? ""
            }
        }
    }
}
