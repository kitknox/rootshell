//
//  GPGKeyDetailView.swift
//  rootshell
//
//  Per-GPG-key detail screen reachable from GPGKeyManagementView.
//  Surfaces what the row can't fit: full fingerprint, per-subkey
//  algorithms / keygrips, and the actions (rename, export public
//  key, delete).
//
//  Mirrors SSHKeyDetailView's structure so users moving between the
//  two settings screens see the same shape.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct GPGKeyDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @StateObject private var keyManager = GPGKeyManager.shared

    let key: GPGKey

    @State private var showingRenameAlert = false
    @State private var newKeyName = ""
    @State private var showingDeleteConfirmation = false
    @State private var showingExportSheet = false
    @State private var errorMessage: String?
    @State private var showingError = false

    var body: some View {
        List {
            if currentKey.schemaVersion < GPGKey.currentSchemaVersion {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Decryption not enabled", systemImage: "exclamationmark.triangle")
                            .font(.subheadline.weight(.semibold))
                        Text("This key was imported before PKDECRYPT support landed. If your original keyring had an encryption subkey, re-import the secret-key block to enable `gpg -d` over the forwarded agent.")
                            .font(.caption)
                            .themedForeground(.secondary)
                    }
                }
                .themedRow()
            }

            Section {
                VStack(alignment: .leading, spacing: 14) {
                    KeyDetailHeader(
                        badge: currentKey.badgeParts,
                        name: currentKey.name,
                        summary: String(localized: "Key ID \(currentKey.shortPrimaryFingerprint)", comment: "GPG key header: long key ID"),
                        chips: [KeyStatusChip(title: currentKey.storageLevel.displayName, systemImage: currentKey.storageLevel.iconName)]
                            + currentKey.roleChips
                    ) {
                        newKeyName = currentKey.name
                        showingRenameAlert = true
                    }
                }
                .padding(.vertical, 6)
                .themedRow()
            }

            Section("Primary Fingerprint") {
                CopyableValueBlock(
                    title: "SHA1",
                    value: currentKey.formattedPrimaryFingerprint,
                    copyText: currentKey.primaryFingerprint.gpgHexUpper
                )
                .themedRow()
            }

            Section {
                ForEach(currentKey.orderedSubkeys, id: \.keygrip) { keygrip, sub in
                    subkeyRow(sub, keygrip: keygrip)
                }
                .themedRow()
            } header: {
                Text(currentKey.keygripIndex.count == 1 ? "Primary Key" : "Primary Key and Subkeys")
            } footer: {
                Text("Keygrips are what the forwarded GPG agent matches on. Copy one if you need to reference a specific key on the remote.")
                    .font(.caption)
            }

            Section("Details") {
                LabeledRow(label: "Imported", value: formattedDate)
                    .themedRow()
            }

            Section {
                Button {
                    showingExportSheet = true
                } label: {
                    Label("Export OpenPGP Public Key", systemImage: "square.and.arrow.up")
                }
                .themedRow()
            } footer: {
                Text("Generates an ASCII-armored public-key block (with a self-signature) that the remote imports with `gpg --import`. Triggers the key's normal auth prompt.")
                    .font(.caption)
            }

            Section {
                Button(role: .destructive) {
                    showingDeleteConfirmation = true
                } label: {
                    Label("Delete Key", systemImage: "trash")
                }
                .themedRow()
            }
        }
        .themedList()
        .navigationTitle("GPG Key Details")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingExportSheet) {
            GPGNativeKeyExportSheet(key: currentKey)
                .themedSubSheet(sheetThemeColors)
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
            Text("Enter a new name for this GPG key.")
        }
        .confirmationDialog(
            "Delete GPG Key?",
            isPresented: $showingDeleteConfirmation
        ) {
            Button("Delete '\(currentKey.name)'", role: .destructive) {
                deleteKey()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Removing this key disables any active GPG forwarding using it. The key cannot be recovered without re-importing.")
        }
        .alert("Error", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Computed

    private var currentKey: GPGKey {
        keyManager.savedKeys.first(where: { $0.id == key.id }) ?? key
    }

    private var formattedDate: String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: currentKey.createdDate)
    }

    // MARK: - Subkey row

    private func subkeyRow(_ sub: GPGSubkeyInfo, keygrip: String) -> some View {
        KeyLabel(badge: [sub.badge]) {
            Text(sub.shortFingerprint).fontDesign(.monospaced)
        } detail: {
            KeyChips(chips: (sub.isPrimary
                ? [KeyStatusChip(title: String(localized: "Primary", comment: "GPG key chip: primary key"), systemImage: "key.fill")]
                : []) + sub.roleChips)
            HStack(spacing: 6) {
                Text("Keygrip \(keygrip)", comment: "GPG key: keygrip value")
                    .font(.caption2.monospaced())
                    .themedDetail()
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                CopyButton(text: keygrip)
            }
        }
    }

    // MARK: - Actions

    private func renameKey() {
        let trimmed = newKeyName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            errorMessage = "Key name cannot be empty"
            showingError = true
            return
        }
        do {
            try keyManager.updateKeyName(id: key.id, newName: trimmed)
            newKeyName = ""
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func deleteKey() {
        do {
            try keyManager.deleteKey(id: key.id)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}
