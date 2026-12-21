import SwiftUI
import CryptoKit

struct SSHKeyDetailView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @StateObject private var sshKeyManager = SSHKeyManager.shared

    let key: SSHKey
    var justSaved = false

    @State private var showingDeleteConfirmation = false
    @State private var showingError = false
    @State private var errorMessage = ""
    @State private var showingSecuritySettings = false

    // Public key display
    @State private var publicKeyString: String = ""
    @State private var isLoadingPublicKey = true
    @State private var showingInstallInstructions = false
    @State private var publicKeyCopied = false

    // Rename functionality
    @State private var showingRenameAlert = false
    @State private var newKeyName = ""

    // Install on server
    @State private var showingCopyIDSheet = false

    // Legacy key unlock
    @State private var showingUnlockAlert = false
    @State private var unlockPassphrase = ""
    @State private var isUnlocking = false

    // OpenPGP public key export
    @State private var showingGPGExportSheet = false

    // User certificate
    @State private var showingCertImport = false
    @State private var showingCertRemoveConfirmation = false
    @State private var certificateCopied = false

    #if targetEnvironment(macCatalyst) && STANDALONE
    // External agent availability probe
    @State private var isCheckingAgentAvailability = false
    @State private var agentAvailability: (ok: Bool, message: String)?
    #endif

    var body: some View {
        List {
            // Identity, status, and the everyday actions
            Section {
                headerCard
                    .themedRow()

                if keyNeedsUnlock {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Unlock Required", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .themedForeground(.orange)
                        Text("This key was imported with a passphrase on another device. Unlock it once to use it here.")
                            .font(.caption)
                            .themedForeground(.secondary)
                        Button {
                            unlockPassphrase = ""
                            showingUnlockAlert = true
                        } label: {
                            Label("Unlock Legacy Key", systemImage: "lock.open")
                        }
                        .buttonStyle(.bordered)
                        .disabled(isUnlocking)
                    }
                    .padding(.vertical, 4)
                    .themedRow()
                }
            }

            // Public Key section
            Section {
                if isLoadingPublicKey {
                    HStack {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text("Loading public key...")
                            .font(.caption)
                            .themedForeground(.secondary)
                    }
                    .padding(.vertical, 4)
                    .themedRow()
                } else {
                    CopyableValueBlock(
                        title: String(localized: "OpenSSH Format", comment: "Public key format label"),
                        value: publicKeyString,
                        isCopyDisabled: !isPublicKeyAvailable
                    )
                    .themedRow()

                    if isPublicKeyAvailable {
                        DisclosureGroup("Add to a Server Manually", isExpanded: $showingInstallInstructions) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Run this on the server to append the key to ~/.ssh/authorized_keys with the permissions sshd expects.")
                                    .font(.caption)
                                    .themedForeground(.secondary)
                                CopyableValueBlock(
                                    title: String(localized: "Shell Command", comment: "Manual key install: command to run on the server"),
                                    value: manualInstallCommand
                                )
                            }
                            .padding(.vertical, 4)
                            .themedRow()
                        }
                        .themedRow()
                    }
                }
            } header: {
                Text("Public Key")
            } footer: {
                if currentKey.nativeFIDO2Info != nil || currentKey.appleFIDO2Info?.requireVerification == true {
                    Text("To enforce user verification on the server, add verify-required followed by a space before this key in authorized_keys.")
                }
            }

            // Fingerprint section
            Section("Fingerprint") {
                if (currentKey.nativeFIDO2Info != nil || currentKey.appleFIDO2Info != nil), let blob = currentKey.publicKeyBlob {
                    let fingerprint = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
                    CopyableValueBlock(title: "SHA256", value: fingerprint, copyText: "SHA256:\(fingerprint)")
                        .themedRow()
                } else {
                    CopyableValueBlock(
                        title: "SHA256",
                        value: fingerprintLines,
                        copyText: "SHA256:\(key.colonFormattedFingerprint)"
                    )
                    .themedRow()
                }
            }

            if let algorithm = currentKey.yubiKeyInfo?.algorithm, let roles = algorithm.signingRoles {
                Section("Hybrid signing") {
                    HybridSigningView(roles: roles, detailed: true)
                        .themedRow()
                    LabeledContent("SSH algorithm", value: algorithm.sshKeyTypeString)
                        .themedRow()
                }
            }

            // Details section
            Section("Details") {
                LabeledRow(label: "Type", value: currentKey.keyType.displayName)
                    .themedRow()
                if let bits = currentKey.keySizeBits {
                    LabeledRow(label: String(localized: "Key Size"), value: String(localized: "\(bits) bits", comment: "SSH key length in bits"))
                        .themedRow()
                }
                if let credential = currentKey.appleFIDO2Info {
                    LabeledRow(label: String(localized: "User Verification"), value: credential.requireVerification
                        ? String(localized: "Required") : String(localized: "Preferred")).themedRow()
                    Text("ECDSA P-256 uses classical signatures. A post-quantum SSH key exchange protects the connection separately.")
                        .font(.caption).themedForeground(.secondary).themedRow()
                }
                if currentKey.externalAgentInfo != nil || currentKey.nativeFIDO2Info != nil {
                    LabeledRow(label: "Algorithm", value: currentKey.effectiveSSHKeyTypeString)
                        .themedRow()
                }
                LabeledRow(label: "Created", value: formattedDate)
                    .themedRow()
                if isSoftwareKey, !keyNeedsUnlock, currentKey.hasPassphrase {
                    LabeledRow(label: "Key Material", value: String(localized: "Migration Pending"))
                        .themedRow()
                }
            }

            // OpenPubkey / Smallstep identity section
            if currentKey.hasManagedCertificate {
                ManagedCertificateSection(key: currentKey)
            }

            // External agent section
            #if targetEnvironment(macCatalyst) && STANDALONE
            if let agentInfo = currentKey.externalAgentInfo {
                Section {
                    LabeledRow(
                        label: String(localized: "Agent", comment: "Agent key field: agent name"),
                        value: ExternalSSHAgentRegistry.shared.agent(for: agentInfo, publicKeyBlob: currentKey.publicKeyBlob)?.name
                            ?? String(localized: "Removed agent", comment: "Agent key field: agent entry no longer exists")
                    )
                    .themedRow()

                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(localized: "Socket", comment: "Agent key field: socket path"))
                            .font(.caption)
                            .themedForeground(.secondary)
                        Text(ExternalSSHAgentRegistry.shared.resolveSocketPath(for: agentInfo, publicKeyBlob: currentKey.publicKeyBlob))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .themedRow()

                    if !agentInfo.comment.isEmpty {
                        LabeledRow(
                            label: String(localized: "Comment", comment: "Agent key field: agent-reported comment"),
                            value: agentInfo.comment
                        )
                        .themedRow()
                    }

                    Button(action: checkAgentAvailability) {
                        HStack {
                            Label(
                                String(localized: "Check Availability", comment: "Agent key: probe the agent for this key"),
                                systemImage: "checkmark.circle"
                            )
                            Spacer()
                            if isCheckingAgentAvailability {
                                ProgressView()
                            } else if let agentAvailability {
                                Text(agentAvailability.message)
                                    .font(.caption)
                                    .themedForeground(agentAvailability.ok ? .green : .red)
                            }
                        }
                    }
                    .disabled(isCheckingAgentAvailability)
                    .themedRow()
                } header: {
                    Text(String(localized: "SSH Agent", comment: "Agent key section header"))
                } footer: {
                    Text(String(
                        localized: "This key lives in the agent; rootshell only keeps the public half. The agent may ask you to approve each signature, and the key only works on this Mac while the agent is running.",
                        comment: "Agent key section footer"
                    ))
                }
            }
            #endif

            // Certificate section
            Section {
                if let cert = currentKey.userCertificate {
                    certificateStatusRow(for: cert, autoRenewed: currentKey.hasManagedCertificate)
                        .themedRow()

                    LabeledRow(label: String(localized: "Key ID", comment: "Cert field: CA-assigned identity"), value: cert.keyID)
                        .themedRow()
                    LabeledRow(label: String(localized: "Serial", comment: "Cert field: serial number"), value: "\(cert.serial)")
                        .themedRow()
                    LabeledRow(
                        label: String(localized: "Principals", comment: "Cert field: valid usernames"),
                        value: cert.validPrincipals.isEmpty
                            ? String(localized: "Any user", comment: "Cert principals: unrestricted")
                            : cert.validPrincipals.joined(separator: ", ")
                    )
                    .themedRow()
                    LabeledRow(label: String(localized: "Valid From", comment: "Cert field: validity start"), value: SSHUserCertificateFormatting.validFrom(cert))
                        .themedRow()
                    LabeledRow(label: String(localized: "Valid Until", comment: "Cert field: validity end"), value: SSHUserCertificateFormatting.validUntil(cert))
                        .themedRow()

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Certificate Authority")
                                .font(.caption)
                                .themedForeground(.secondary)
                            Spacer()
                            Text(cert.caKeyType)
                                .font(.caption)
                                .themedForeground(.secondary)
                            Button {
                                UIPasteboard.general.string = cert.caFingerprint
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        Text(cert.caFingerprint)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .themedForeground(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .themedRow()

                    Button(action: copyCertificate) {
                        HStack(spacing: 4) {
                            Image(systemName: certificateCopied ? "checkmark" : "doc.on.doc")
                            Text(certificateCopied ? String(localized: "Copied", comment: "Copy button state: copied") : String(localized: "Copy Certificate", comment: "Cert detail: copy button"))
                        }
                    }
                    .themedRow()

                    // OpenPubkey and Smallstep certificates are managed by the section
                    // above (renew / re-login); manual replace or remove
                    // would orphan the identity.
                    if !currentKey.hasManagedCertificate {
                        Button(action: { showingCertImport = true }) {
                            Label("Replace Certificate…", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .themedRow()

                        Button(role: .destructive, action: { showingCertRemoveConfirmation = true }) {
                            Label("Remove Certificate", systemImage: "xmark.seal")
                        }
                        .themedRow()
                    }
                } else {
                    Button(action: { showingCertImport = true }) {
                        Label("Add Certificate", systemImage: "checkmark.seal")
                    }
                    .themedRow()
                }
            } header: {
                Text("Certificate")
            } footer: {
                if currentKey.userCertificate == nil {
                    Text("Attach an OpenSSH user certificate (-cert.pub) issued for this key by a certificate authority. The certificate is offered first when connecting; servers configured with TrustedUserCAKeys accept it without an authorized_keys entry.")
                }
            }

            // Default keys section
            Section {
                Toggle("Include in Default Keys", isOn: Binding(
                    get: { sshKeyManager.isDefault(id: key.id) },
                    set: { enabled in
                        if enabled {
                            sshKeyManager.addToDefaults(id: key.id)
                        } else {
                            sshKeyManager.removeFromDefaults(id: key.id)
                        }
                    }
                ))
                .themedRow()

                if sshKeyManager.isDefault(id: key.id),
                   let priority = sshKeyManager.defaultPriority(for: key.id) {
                    HStack {
                        Text("Priority")
                        Spacer()
                        Text("\(priority + 1) of \(sshKeyManager.defaultKeyIDs.count)")
                            .themedForeground(.secondary)
                    }
                    .themedRow()

                    NavigationLink("Manage Default Keys Order") {
                        DefaultKeysOrderView()
                    }
                    .themedRow()
                }
            } footer: {
                if defaultKeyAttemptCount > 6 {
                    Text("Warning: SSH servers typically allow only 6 authentication attempts, and a key with a certificate uses two (certificate, then plain key). Consider removing some default keys.")
                        .themedForeground(.orange)
                } else {
                    Text("Default keys are tried in order when connecting following the selected key")
                }
            }

            // Security section
            Section("Security") {
                // Storage level
                if currentKey.isPasskey {
                    HStack {
                        Label("Storage", systemImage: "person.badge.key.fill")
                        Spacer()
                        Text("Passkey Provider")
                            .themedForeground(.secondary)
                    }
                    .themedRow()
                } else {
                    HStack {
                        Label(currentKey.yubiKeyInfo == nil ? "Storage" : "Key reference storage", systemImage: currentKey.storageLevel.iconName)
                        Spacer()
                        Text(currentKey.storageLevel.displayName)
                            .themedForeground(.secondary)
                    }
                    .themedRow()
                }

                // Authentication requirement
                if currentKey.nativeFIDO2Info != nil {
                    LabeledContent {
                        Text("Required")
                    } label: {
                        Label("User Verification", systemImage: "lock.shield")
                    }
                    .themedRow()
                } else {
                    HStack {
                        if currentKey.appleFIDO2Info != nil && !currentKey.isPasskey {
                            Label("Device Authentication", systemImage: currentKey.authRequirement.iconName)
                        } else {
                            Label("Authentication", systemImage: currentKey.authRequirement.iconName)
                        }
                        Spacer()
                        Text(currentKey.authRequirement.displayName)
                            .themedForeground(.secondary)
                    }
                    .themedRow()
                }

                // Last modified date if available
                if let modifiedDate = currentKey.securityModifiedDate {
                    HStack {
                        Text("Last Modified")
                        Spacer()
                        Text(formatDate(modifiedDate))
                            .themedForeground(.secondary)
                    }
                    .themedRow()
                }

                // Change security settings. Secure Enclave keys bake their
                // biometric/passcode gate into the enclave key at creation
                // time (it is immutable), so editing it after the fact would
                // desync metadata from real behavior — hide the control and
                // explain instead.
                if currentKey.isPasskey {
                    Text("The passkey and its per-use verification are managed by your passkey provider (iCloud Keychain or a third-party manager like 1Password). Its private key cannot be viewed, exported, or reconfigured by rootshell.")
                        .font(.caption)
                        .themedForeground(.secondary)
                        .themedRow()
                } else if currentKey.nativeFIDO2Info != nil {
                    Text("This resident OpenSSH key uses USB in rootshell Standalone on Mac or NFC on iPhone. Each signature requires verification. The reference stays on this device. Import it separately on compatible devices.")
                        .font(.caption).themedForeground(.secondary).themedRow()
                } else if currentKey.externalAgentInfo != nil {
                    Text("This key is served by an SSH agent on this Mac. It stays on this device and its security is managed by the agent, so storage and authentication settings can't be changed here.")
                        .font(.caption)
                        .themedForeground(.secondary)
                        .themedRow()
                } else if currentKey.secureEnclaveInfo == nil {
                    Button(action: {
                        showingSecuritySettings = true
                    }) {
                        HStack {
                            Image(systemName: "shield.checkerboard")
                            Text("Change Security Settings")
                        }
                    }
                    .themedRow()
                } else {
                    Text("This key is generated in and bound to this device's Secure Enclave. Its protection cannot be exported, backed up, synced, or changed after creation.")
                        .font(.caption)
                        .themedForeground(.secondary)
                        .themedRow()
                }
            }

            // OpenPGP export: only for keys SSHKeyGPGBridge can sign with
            // (cached keygrip). FIDO2 keys never qualify.
            if let keygripHex = currentKey.gpgKeygripHex {
                Section {
                    Button(action: { showingGPGExportSheet = true }) {
                        Label("Export OpenPGP Public Key", systemImage: "lock.shield")
                    }
                    .themedRow()

                    CopyableValueBlock(
                        title: String(localized: "Keygrip", comment: "OpenPGP keygrip label"),
                        value: keygripHex
                    )
                    .themedRow()
                } header: {
                    Text("OpenPGP")
                } footer: {
                    Text("Export the public key and `gpg --import` it on the remote so forwarded GPG signing can use this key. After import, `gpg --with-keygrip --list-keys` on the remote should show this keygrip.")
                }
            }

            // Delete section
            Section {
                Button(role: .destructive, action: {
                    showingDeleteConfirmation = true
                }) {
                    HStack {
                        Spacer()
                        Text("Delete Key")
                        Spacer()
                    }
                }
                .themedRow()
            }
        }
        .themedList()
        .navigationTitle(justSaved ? Text("Key Saved") : Text("SSH Key Details"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if justSaved {
                ToolbarItem(placement: .confirmationAction) { PanelBarButton.confirm("Done") { dismiss() } }
            }
        }
        .alert("Delete Key", isPresented: $showingDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                deleteKey()
            }
        } message: {
            if currentKey.isPasskey {
                Text(
                    "This removes '\(currentKey.name)' from rootshell on your synced devices. The passkey itself remains in your passkey provider (Passwords, 1Password, etc.) until you delete it there."
                )
            } else {
                Text("Are you sure you want to delete the key '\(currentKey.name)'? This cannot be undone.")
            }
        }
        .alert("Error", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .sheet(isPresented: $showingSecuritySettings) {
            SSHKeySecuritySettingsView(key: currentKey)
                .themedSubSheet(sheetThemeColors)
        }
        .sheet(isPresented: $showingCopyIDSheet) {
            SSHCopyIDView(key: currentKey)
                .themedSubSheet(sheetThemeColors)
        }
        .sheet(isPresented: $showingGPGExportSheet) {
            SSHKeyGPGExportSheet(key: currentKey)
                .themedSubSheet(sheetThemeColors)
        }
        .navigationDestination(isPresented: $showingCertImport) {
            SSHUserCertificateImportView(targetKey: currentKey, embedInNavigationStack: false)
        }
        .alert("Remove Certificate", isPresented: $showingCertRemoveConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                sshKeyManager.removeUserCertificate(keyID: key.id)
            }
        } message: {
            Text("Remove the certificate from '\(currentKey.name)'? The key itself is not affected; connections will use the plain key.")
        }
        .alert("Unlock Legacy Key", isPresented: $showingUnlockAlert) {
            SecureField("Passphrase", text: $unlockPassphrase)
            Button("Cancel", role: .cancel) {
                unlockPassphrase = ""
            }
            Button("Unlock") {
                unlockLegacyKey()
            }
        } message: {
            Text("This key was imported with a passphrase on another device. Enter it once to decrypt the key; it will then be protected by the Keychain and won't need the passphrase again.")
        }
        .alert("Rename Key", isPresented: $showingRenameAlert) {
            TextField("Key name", text: $newKeyName)
            Button("Cancel", role: .cancel) {
                newKeyName = ""
            }
            Button("Rename") {
                renameKey()
            }
        } message: {
            Text("Enter a new name for this SSH key.")
        }
        .onAppear {
            loadPublicKey()
        }
        #if targetEnvironment(macCatalyst) && STANDALONE
        .task {
            // Makes the Agent/Socket rows show the verified socket.
            await ExternalSSHAgentRegistry.shared.verifyAgent(forKeyID: key.id)
        }
        #endif
    }

    // MARK: - Header

    private var accentColor: Color {
        sheetThemeColors?.accentColor ?? .accentColor
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                KeyTypeBadge(label: currentKey.badgeLabel, tint: currentKey.keyType.badgeTint)

                VStack(alignment: .leading, spacing: 2) {
                    Button {
                        newKeyName = currentKey.name
                        showingRenameAlert = true
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(currentKey.name)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Image(systemName: "pencil")
                                .font(.subheadline)
                                .themedForeground(accentColor)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(String(localized: "Renames the key", comment: "SSH key header: rename hint"))

                    Text(keySummary)
                        .font(.subheadline)
                        .themedForeground(.secondary)
                }
            }

            FlowLayout(spacing: 6) {
                ForEach(statusChips) { chip in
                    let fill = chip.tint.opacity(0.15)
                    HStack(spacing: 4) {
                        Image(systemName: chip.systemImage)
                            .imageScale(.small)
                        Text(chip.title)
                    }
                    .font(.caption.weight(.medium))
                    .themedForeground(chip.tint)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .themedSurface(fill)
                    .background(fill, in: Capsule())
                }
            }

            HStack(spacing: 8) {
                Button(action: copyPublicKey) {
                    actionLabel(
                        publicKeyCopied
                            ? String(localized: "Copied", comment: "Copy button state: copied")
                            : String(localized: "Copy Key", comment: "SSH key header action: copy public key"),
                        systemImage: publicKeyCopied ? "checkmark" : "doc.on.doc"
                    )
                }

                ShareLink(item: publicKeyString) {
                    actionLabel(String(localized: "Share", comment: "SSH key header action: share public key"), systemImage: "square.and.arrow.up")
                }

                Button { showingCopyIDSheet = true } label: {
                    actionLabel(String(localized: "Install", comment: "SSH key header action: install on a server"), systemImage: "arrow.up.doc")
                }
            }
            .buttonStyle(KeyActionButtonStyle(tint: accentColor))
            .disabled(!isPublicKeyAvailable)
        }
        .padding(.vertical, 6)
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .frame(height: 22)
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    /// "Ed25519 · 256-bit"
    private var keySummary: String {
        guard let bits = currentKey.keySizeBits else { return currentKey.keyType.displayName }
        return "\(currentKey.keyType.displayName) · " + String(localized: "\(bits)-bit", comment: "SSH key header: key length")
    }

    private struct StatusChip: Identifiable {
        let title: String
        let systemImage: String
        let tint: Color
        var id: String { title }

        static let certificateValid = StatusChip(title: String(localized: "Certificate", comment: "SSH key chip: valid certificate attached"), systemImage: "checkmark.seal.fill", tint: .green)
        static let certificateExpiring = StatusChip(title: String(localized: "Certificate Expiring", comment: "SSH key chip"), systemImage: "exclamationmark.triangle.fill", tint: .orange)
        static let certificateExpired = StatusChip(title: String(localized: "Certificate Expired", comment: "SSH key chip"), systemImage: "xmark.seal.fill", tint: .red)
    }

    private var statusChips: [StatusChip] {
        var chips: [StatusChip] = [protectionChip]
        if let priority = sshKeyManager.defaultPriority(for: key.id) {
            let title = sshKeyManager.defaultKeyIDs.count > 1
                ? String(localized: "Default #\(priority + 1)", comment: "SSH key chip: default key with priority")
                : String(localized: "Default", comment: "SSH key chip: default key")
            chips.append(StatusChip(title: title, systemImage: "star.fill", tint: .yellow))
        }
        if currentKey.hasManagedCertificate {
            chips.append(managedCertificateChip(expiry: currentKey.managedCertificateExpiry))
        } else if let cert = currentKey.userCertificate {
            chips.append(certificateChip(cert))
        }
        if keyNeedsUnlock {
            chips.append(StatusChip(title: String(localized: "Unlock Required"), systemImage: "exclamationmark.triangle.fill", tint: .orange))
        }
        return chips
    }

    /// Where the private key lives.
    private var protectionChip: StatusChip {
        if currentKey.isPasskey {
            return StatusChip(title: String(localized: "Passkey"), systemImage: "person.badge.key.fill", tint: .blue)
        }
        if currentKey.secureEnclaveInfo != nil {
            return StatusChip(title: String(localized: "Secure Enclave"), systemImage: "lock.shield.fill", tint: .indigo)
        }
        if currentKey.yubiKeyInfo != nil {
            return StatusChip(title: String(localized: "YubiKey"), systemImage: "key.viewfinder", tint: .orange)
        }
        if currentKey.appleFIDO2Info != nil || currentKey.nativeFIDO2Info != nil {
            return StatusChip(title: String(localized: "Security Key", comment: "SSH key chip: FIDO2 hardware key"), systemImage: "key.viewfinder", tint: .teal)
        }
        if currentKey.externalAgentInfo != nil {
            return StatusChip(title: String(localized: "SSH Agent", comment: "Agent key section header"), systemImage: "key.radiowaves.forward", tint: .mint)
        }
        return StatusChip(title: currentKey.storageLevel.displayName, systemImage: currentKey.storageLevel.iconName, tint: .secondary)
    }

    /// Mirrors certificateStatusRow's states.
    private func certificateChip(_ cert: SSHUserCertificateInfo) -> StatusChip {
        if cert.isExpired { return .certificateExpired }
        if cert.isNotYetValid {
            return StatusChip(title: String(localized: "Certificate Not Yet Valid", comment: "SSH key chip"), systemImage: "exclamationmark.triangle.fill", tint: .orange)
        }
        if cert.isExpiringSoon { return .certificateExpiring }
        return .certificateValid
    }

    /// OpenPubkey / Smallstep: colored by when renewal is due, like the key list's badge.
    private func managedCertificateChip(expiry: Date?) -> StatusChip {
        guard let remaining = expiry?.timeIntervalSinceNow else { return .certificateValid }
        if remaining <= 0 { return .certificateExpired }
        if remaining < 3600 { return .certificateExpiring }
        return .certificateValid
    }

    // MARK: - Computed Properties

    private var isPublicKeyAvailable: Bool {
        !isLoadingPublicKey && !publicKeyString.isEmpty && !publicKeyString.hasPrefix("#")
    }

    /// One command that creates ~/.ssh and appends the key with sshd's required modes.
    private var manualInstallCommand: String {
        let quoted = publicKeyString.replacingOccurrences(of: "'", with: "'\\''")
        return "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '\(quoted)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    }

    /// Eight bytes per line, so wrapping never splits a byte.
    private var fingerprintLines: String {
        let bytes = key.colonFormattedFingerprint.split(separator: ":")
        return stride(from: 0, to: bytes.count, by: 8)
            .map { bytes[$0..<min($0 + 8, bytes.count)].joined(separator: ":") }
            .joined(separator: "\n")
    }

    /// Get the current state of the key from the manager (to reflect any updates)
    private var currentKey: SSHKey {
        sshKeyManager.findKey(id: key.id) ?? key
    }

    private var isDefault: Bool {
        sshKeyManager.isDefault(id: key.id)
    }

    /// Keys backed by software material in the Keychain (not hardware/agent references)
    private var isSoftwareKey: Bool {
        currentKey.yubiKeyInfo == nil &&
        currentKey.appleFIDO2Info == nil && currentKey.nativeFIDO2Info == nil &&
        currentKey.secureEnclaveInfo == nil &&
        currentKey.externalAgentInfo == nil
    }

    private var keyNeedsUnlock: Bool {
        sshKeyManager.keysNeedingUnlock.contains(key.id)
    }

    private func unlockLegacyKey() {
        let passphrase = unlockPassphrase
        unlockPassphrase = ""
        guard !passphrase.isEmpty else { return }
        isUnlocking = true
        Task {
            defer { isUnlocking = false }
            do {
                try await sshKeyManager.unlockLegacyKey(id: key.id, passphrase: passphrase)
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    /// Server auth attempts the default keys consume: certified keys count twice
    /// (certificate offer, then plain-key fallback).
    private var defaultKeyAttemptCount: Int {
        sshKeyManager.defaultKeyIDs.reduce(0) { total, id in
            total + (sshKeyManager.findKey(id: id)?.userCertificate != nil ? 2 : 1)
        }
    }

    private var formattedDate: String {
        formatDate(key.createdDate)
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    // MARK: - Actions

    #if targetEnvironment(macCatalyst) && STANDALONE
    private func checkAgentAvailability() {
        guard let agentInfo = currentKey.externalAgentInfo,
              let publicKeyBlob = currentKey.publicKeyBlob else { return }

        isCheckingAgentAvailability = true
        agentAvailability = nil
        Task {
            defer { isCheckingAgentAvailability = false }
            let registry = ExternalSSHAgentRegistry.shared
            // Explicit check: bypass cached results so an agent that just
            // came back is seen now.
            await registry.verifyAgent(for: agentInfo, publicKeyBlob: publicKeyBlob, force: true)
            let socketPath = registry.resolveSocketPath(for: agentInfo, publicKeyBlob: publicKeyBlob)
            let result: (ok: Bool, message: String) = await Task.detached(priority: .userInitiated) {
                do {
                    let identities = try ExternalSSHAgentClient(socketPath: socketPath).listIdentities()
                    if identities.contains(where: { $0.publicKeyBlob == publicKeyBlob }) {
                        return (true, String(localized: "Available", comment: "Agent key availability: key present"))
                    }
                    return (false, String(localized: "Not in agent", comment: "Agent key availability: key missing"))
                } catch {
                    return (false, error.localizedDescription)
                }
            }.value
            agentAvailability = result
        }
    }
    #endif

    private func loadPublicKey() {
        isLoadingPublicKey = true

        Task {
            do {
                let line = try SSHPublicKeyFormatter.authorizedKeysLine(for: currentKey)

                await MainActor.run {
                    publicKeyString = line
                    isLoadingPublicKey = false
                }
            } catch {
                await MainActor.run {
                    publicKeyString = "# Unable to load public key: \(error.localizedDescription)"
                    isLoadingPublicKey = false
                }
            }
        }
    }

    private func copyPublicKey() {
        UIPasteboard.general.string = publicKeyString
        publicKeyCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            publicKeyCopied = false
        }
    }

    private func copyCertificate() {
        guard let cert = currentKey.userCertificate else { return }
        UIPasteboard.general.string = cert.exportLine(fallbackComment: currentKey.name)
        certificateCopied = true

        // Reset the copied state after 2 seconds
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            certificateCopied = false
        }
    }

    private func deleteKey() {
        do {
            try sshKeyManager.deleteKey(id: key.id)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func renameKey() {
        let trimmedName = newKeyName.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else {
            errorMessage = "Key name cannot be empty"
            showingError = true
            return
        }

        sshKeyManager.updateKeyName(id: key.id, newName: trimmedName)
        newKeyName = ""
    }
}

// MARK: - Helper Views

/// Equal-width tinted tile for the key header's actions. Borderless, so
/// several can share one list row without the row swallowing taps.
private struct KeyActionButtonStyle: ButtonStyle {
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = tint.opacity(configuration.isPressed ? 0.26 : 0.14)
        return configuration.label
            .font(.caption.weight(.medium))
            .themedForeground(tint)
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.vertical, 4)
            .themedSurface(fill)
            .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct LabeledRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .themedForeground(.secondary)
        }
    }
}

#Preview {
    NavigationView {
        SSHKeyDetailView(
            key: SSHKey(
                name: "Work Server",
                keyType: .ed25519,
                fingerprint: "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2",
                hasPassphrase: true
            )
        )
    }
}
