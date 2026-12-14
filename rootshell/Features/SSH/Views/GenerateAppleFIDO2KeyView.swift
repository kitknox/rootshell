//
//  GenerateAppleFIDO2KeyView.swift
//  rootshell
//
//  UI for generating WebAuthn SSH credentials via Apple AuthenticationServices.
//  Supports platform passkeys (any passkey provider) and external security keys.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UIKit
import AuthenticationServices

// MARK: - Window Finder Helper

/// Gets the frontmost key window so Authentication Services presents above the
/// settings sidebar that initiated the request.
private func getKeyWindow() -> UIWindow? {
    let activeScenes = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .filter { $0.activationState == .foregroundActive }

    return activeScenes.lazy
        .compactMap { scene in scene.windows.first(where: { $0.isKeyWindow }) }
        .first
        ?? activeScenes.lazy
        .flatMap(\.windows)
        .first(where: { !$0.isHidden })
}

/// View for generating a passkey or external FIDO2 SSH credential.
struct GenerateAppleFIDO2KeyView: View {
    let backing: AppleFIDO2CredentialBacking

    @State private var keyName = ""
    @State private var storageLevel: KeyStorageLevel = .backupOnly
    @State private var requireVerification = false
    @State private var generation: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var saved: SSHKey?

    private var isPasskey: Bool { backing.isPasskey }

    var body: some View {
        if let saved {
            SSHKeyDetailView(key: saved, justSaved: true)
        } else {
            Form {
                Section {
                    if isPasskey {
                        SecurityKeyIntro(
                            symbol: "person.badge.key.fill", title: "Sign with a passkey",
                            detail: "Your passkey provider stores the key and verifies you each time you sign."
                        )
                    } else {
                        SecurityKeyIntro(
                            symbol: "key.viewfinder", title: "Sign with a security key",
                            detail: "Connect or tap your key when prompted. The private key stays on it."
                        )
                    }
                }

                Section("Name") {
                    SecurityKeyNameField(name: $keyName)
                }

                if !isPasskey {
                    Section {
                        Picker(selection: $storageLevel) {
                            ForEach(KeyStorageLevel.allCases, id: \.self) { level in
                                Text(level.displayName).tag(level)
                            }
                        } label: {
                            Label("Storage", systemImage: storageLevel.iconName)
                        }
                        .themedRow()
                    } footer: {
                        switch storageLevel {
                        case .deviceOnly: Text("The key reference stays on this device and is excluded from backups.")
                        case .backupOnly: Text("Back up the key reference, or choose iCloud to use your key on other devices.")
                        case .iCloudSync: Text("Only the reference and public key sync. The private key stays on your security key.")
                        }
                    }

                    Section {
                        Toggle(isOn: $requireVerification) {
                            Label("Require PIN or Biometrics", systemImage: "lock.shield")
                        }
                        .themedRow()
                    } footer: {
                        if requireVerification {
                            Text("Your key must verify you during setup and each time you sign. Use this for servers with verify-required.")
                        } else {
                            Text("The system asks for verification when available. Some keys only require a touch.")
                        }
                    }
                }

                Section {
                    SecurityKeyAction(
                        title: isPasskey ? "Create Passkey" : "Register Security Key",
                        progress: isPasskey ? "Creating passkey…" : "Waiting for security key…",
                        busy: generation != nil, action: generateKey
                    )
                    .disabled(!SecurityKeyNameField.isValid(keyName))
                } footer: {
                    Text("WebAuthn uses ECDSA P-256. For post-quantum signing, choose an ML-DSA hybrid in Generate New Key.")
                }
            }
            .themedList()
            .disabled(generation != nil)
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .navigationTitle(isPasskey ? Text("Passkey") : Text("FIDO2 Security Key"))
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear { generation?.cancel() }
            .alert("Registration Failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func generateKey() {
        guard generation == nil, SecurityKeyNameField.isValid(keyName) else { return }
        let name = keyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let storage = isPasskey ? .iCloudSync : storageLevel
        let verification = isPasskey || requireVerification
        generation = Task {
            defer { generation = nil }
            do {
                let generator = AppleFIDO2KeyGenerator()
                generator.setPresentationAnchor(getKeyWindow())
                let info = try await generator.generateKey(userName: name, backing: backing, requireVerification: verification)
                try Task.checkCancellation()
                var key = SSHKey(
                    name: name, keyType: isPasskey ? .applePasskey : .appleFIDO2, fingerprint: info.fingerprint,
                    storageLevel: storage, authRequirement: isPasskey ? .perUse : .none
                )
                key.appleFIDO2Info = info
                key.publicKeyBlob = info.publicKeySSH
                try SSHKeyManager.shared.saveAppleFIDO2Reference(key)
                saved = key
            } catch AppleFIDO2Error.cancelled {
                // The user dismissed the system sheet.
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }
}

// MARK: - Shared security key controls

struct SecurityKeyIntro: View {
    @Environment(\.sheetThemeColors) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        let accent = theme?.accentColor ?? .accentColor
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        layout {
            Image(systemName: symbol)
                .font(.title2.weight(.medium))
                .symbolRenderingMode(.hierarchical)
                .themedForeground(accent)
                .frame(minWidth: 48, minHeight: 48)
                .themedSurface(accent.opacity(0.12))
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).themedForeground(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .themedSurface(accent.opacity(0.09))
        .themedSurface(theme?.rowBackground ?? .clear)
        .listRowBackground(
            (theme?.rowBackground ?? Color(uiColor: .secondarySystemGroupedBackground))
                .overlay {
                    LinearGradient(colors: [accent.opacity(0.09), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        )
    }
}

struct SecurityKeyNameField: View {
    @Binding var name: String

    static func isValid(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    var body: some View {
        TextField("Key Name", text: $name, prompt: Text("Work server"))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .themedRow()
    }
}

struct SecurityKeyAction: View {
    let title: LocalizedStringKey
    let progress: LocalizedStringKey
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if busy { ProgressView().controlSize(.small) }
                Text(busy ? progress : title).fontWeight(.medium)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .disabled(busy)
        .themedRow()
    }
}

#Preview("Generate Apple FIDO2 Key") { NavigationStack { GenerateAppleFIDO2KeyView(backing: .securityKey) } }
