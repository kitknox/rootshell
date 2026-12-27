//
//  YubiKeyManagementView.swift
//  rootshell
//
//  UI for managing YubiKey hardware security keys
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import YubiKit

/// View for managing YubiKey PIV hardware security keys
/// Note: FIDO2 keys are managed via Apple AuthenticationServices (Settings > SSH Keys > FIDO2 Security Key)
struct YubiKeyManagementView: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    var connectionManager = YubiKeyConnectionManager.shared
    @ObservedObject private var keyManager = SSHKeyManager.shared

    @State private var isDiscovering = false
    @State private var discoveredKeys: [DiscoveredYubiKeyKey] = []
    @State private var errorMessage: String?
    @State private var showingError = false
    @State private var pinInput = ""
    @State private var selectedTransport: YubiKeyConnectionMethod?
    @State private var showingGenerateSheet = false
    @State private var generatedKey: [GeneratedYubiKeyKey]?
    @State private var showingGeneratedKeySheet = false
    @State private var showingPINChangeSheet = false
    @State private var isChangingPIN = false
    /// YubiKey shown when Change PIV PIN was opened.
    @State private var pinChangeSerial: UInt32?
    @State private var showingDeleteConfirmation = false
    @State private var keyToDelete: DiscoveredYubiKeyKey?
    @State private var isDeletingKey = false
    @State private var showingImportSheet = false
    @State private var importResult: YubiKeyKeyImporter.ImportResult?
    @State private var showingImportResultSheet = false
    @State private var discoverTask: Task<Void, Never>?
    /// Bumped per discovery run, so a superseded run that finishes late
    /// doesn't clear the spinner of the one that replaced it.
    @State private var discoverRun = 0

    var body: some View {
        List {
            Section {
                statusCard
                    .themedRow()
            } footer: {
                if let transport = connectionManager.connectionState.connectingTransport {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Waiting for YubiKey... Tap Cancel to stop.")
                        if transport == .usbc {
                            Text("Already plugged in? The key's smart card (PIV) interface may be turned off for USB. Turn it on in Yubico Authenticator, or run `ykman config usb --enable PIV`.")
                        }
                    }
                } else if listedKeys.isEmpty {
                    Text("Already use [yubikey-agent](https://github.com/FiloSottile/yubikey-agent)? Connect the same YubiKey and import its keys to use them here.")
                }
            }

            // Discovered Keys
            if !listedKeys.isEmpty {
                Section {
                    ForEach(listedKeys) { key in
                        switch key.state {
                        case .unverified:
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Unverified slot \(key.slot?.shortName ?? "")", systemImage: "exclamationmark.triangle")
                                    .font(.headline)
                                Text("Couldn’t verify the private key. Reconnect the YubiKey and choose Refresh PIV Keys.")
                                    .font(.subheadline)
                                    .themedForeground(.secondary)
                            }
                            .themedRow()
                        case .inconsistent:
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Inconsistent slot \(key.slot?.shortName ?? "")", systemImage: "exclamationmark.triangle")
                                    .font(.headline)
                                Text("The certificate has no matching private key in this slot. Check the key and certificate before importing.")
                                    .font(.subheadline)
                                    .themedForeground(.secondary)
                            }
                            .themedRow()
                        case .needsCleanup:
                            VStack(alignment: .leading, spacing: 6) {
                                Text("No private key in \(key.slot?.displayName ?? "this slot")")
                                Button("Clean Up Slot…", role: .destructive) { requestDeletion(key) }
                                    .buttonStyle(.borderless)
                            }
                            .themedRow()
                        case .available:
                            DiscoveredKeyRow(key: key, savedKey: savedKey(for: key)) { name in
                                importKey(key, name: name)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    requestDeletion(key)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .themedRow()
                        }
                    }
                } header: {
                    Text("Keys on YubiKey")
                } footer: {
                    if listedKeys.contains(where: { $0.state == .available }) {
                        Text("Swipe left on a key to delete it from the YubiKey.")
                    }
                }
            }

            // PIV Actions. Over NFC each action opens its own session, so they
            // stay available after the discovery session has ended.
            if canRunPIVActions {
                Section {
                    Button {
                        showingGenerateSheet = true
                    } label: {
                        Label("Generate PIV Key", systemImage: "plus.circle")
                    }
                    .themedRow()

                    Button {
                        showingImportSheet = true
                    } label: {
                        Label("Import Key from Keychain", systemImage: "square.and.arrow.down")
                    }
                    .themedRow()

                    Button {
                        do {
                            pinChangeSerial = try connectionManager.confirmableSerial()
                            showingPINChangeSheet = true
                        } catch {
                            errorMessage = error.localizedDescription
                            showingError = true
                        }
                    } label: {
                        Label("Change PIV PIN", systemImage: "lock.rotation")
                    }
                    .disabled(isChangingPIN)
                    .themedRow()

                    Button {
                        if connectionManager.connectionState.isConnected {
                            discoverKeys()
                        } else {
                            connectAndDiscover()
                        }
                    } label: {
                        Label("Refresh PIV Keys", systemImage: "arrow.clockwise")
                    }
                    .disabled(isDiscovering)
                    .themedRow()
                } header: {
                    Text("PIV Actions")
                } footer: {
                    Text("PIV keys use slots and require a 6-8 character PIN.")
                }
            }

            // Saved keys, one section per YubiKey
            let groups = savedKeyGroups
            ForEach(groups) { group in
                Section {
                    ForEach(group.keys) { key in
                        NavigationLink {
                            SSHKeyDetailView(key: key)
                                .settingsCloseItem()
                        } label: {
                            YubiKeyKeyRow(key: key)
                        }
                        .themedRow()
                    }
                    .onDelete { indexSet in
                        deleteKeys(at: indexSet, from: group.keys)
                    }
                } header: {
                    HStack {
                        YubiKeyLabel(formFactor: connectionManager.formFactor(ofSerial: group.serial), serial: group.serial)
                        Spacer()
                        Text("^[\(group.keys.count) saved key](inflect: true)")
                            .font(.subheadline)
                    }
                } footer: {
                    if group.id == groups.last?.id {
                        if groups.contains(where: \.hasHybridKey) {
                            Text("Hybrid keys require both signatures. The hardware private key stays on the YubiKey. rootshell reads the encrypted software seed from the YubiKey and decrypts it in memory to sign.")
                        } else {
                            Text("These keys reference your YubiKey hardware. The actual private keys never leave the device.")
                        }
                    }
                }
            }
        }
        .themedList()
        .navigationTitle("YubiKey")
        .alert("Error", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? String(localized: "Unknown error", comment: "Generic error fallback message"))
        }
        .modifier(YubiKeyPINSubSheet())
        .sheet(isPresented: $showingGenerateSheet) {
            GenerateYubiKeyKeyView { generated, discovered in
                generatedKey = generated
                showingGenerateSheet = false
                showingGeneratedKeySheet = true
                for key in discovered { showKeyInSlot(key) }
            }
            .themedSubSheet(sheetThemeColors)
        }
        .sheet(isPresented: $showingGeneratedKeySheet) {
            if let key = generatedKey {
                GeneratedKeyResultView(keys: key) {
                    showingGeneratedKeySheet = false
                    generatedKey = nil
                }
                .themedSubSheet(sheetThemeColors)
            }
        }
        .sheet(isPresented: $showingPINChangeSheet) {
            YubiKeyPINChangeView(
                formFactor: pinChangeSerial.map(connectionManager.formFactor(ofSerial:)) ?? .unknown
            ) { oldPIN, newPIN in
                showingPINChangeSheet = false
                changePIN(oldPIN: oldPIN, newPIN: newPIN)
            } onCancel: {
                showingPINChangeSheet = false
            }
            .themedSubSheet(sheetThemeColors)
        }
        .sheet(isPresented: $showingImportSheet, onDismiss: {
            showingImportResultSheet = importResult != nil
        }) {
            ImportKeyToYubiKeyView { result in
                importResult = result
                showingImportSheet = false
                let key = result.yubiKeySSHKey
                if let info = key.yubiKeyInfo, let blob = key.publicKeyBlob {
                    showKeyInSlot(DiscoveredYubiKeyKey(
                        yubiKeySerial: info.serialNumber,
                        slot: info.pivSlot,
                        algorithm: info.algorithm,
                        publicKeyData: blob,
                        fingerprint: key.fingerprint,
                        hardwareSPKI: result.hardwareSPKI, state: .available,
                        pinPolicy: info.pinPolicy,
                        touchPolicy: info.touchPolicy
                    ))
                }
            }
            .themedSubSheet(sheetThemeColors)
        }
        .sheet(isPresented: $showingImportResultSheet, onDismiss: { importResult = nil }) {
            if let result = importResult {
                ImportKeyResultView(result: result) {
                    showingImportResultSheet = false
                    importResult = nil
                }
                .themedSubSheet(sheetThemeColors)
            }
        }
        .alert(
            keyToDelete?.state == .needsCleanup ? Text("Clean Up YubiKey Slot?") : Text("Delete Key from YubiKey?"),
            isPresented: $showingDeleteConfirmation, presenting: keyToDelete
        ) { key in
            Button("Cancel", role: .cancel) { keyToDelete = nil }
            Button("Delete", role: .destructive) {
                keyToDelete = nil
                deleteKeyFromYubiKey(key)
            }
        } message: { key in
            let slot = key.slot?.displayName ?? "this slot"
            if key.state == .needsCleanup {
                if key.algorithm.isHybrid {
                    Text("This permanently deletes the certificate and hybrid key data in \(slot) on YubiKey \(String(key.yubiKeySerial)) and removes matching saved references. This cannot be undone.")
                } else {
                    Text("This permanently deletes the certificate in \(slot) on YubiKey \(String(key.yubiKeySerial)) and removes matching saved references. This cannot be undone.")
                }
            } else {
                Text("This will permanently delete the key from \(slot). This cannot be undone.")
            }
        }
        .overlay {
            if isChangingPIN || isDeletingKey {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.5)
                    Text(overlayMessage)
                        .font(.headline)
                }
                .padding(32)
                .background(.regularMaterial)
                .cornerRadius(16)
            }
        }
        .onChange(of: connectionManager.connectionState) { oldState, newState in
            // Auto-discover keys when YubiKey connects spontaneously via USB-C/Lightning.
            // NFC connects only for an explicit action, which owns the session.
            if case .connected(_, let method) = newState, method != .nfc, !oldState.isConnected {
                // Only auto-discover if we're not already discovering (e.g., from connectAndDiscover)
                if !isDiscovering && discoveredKeys.isEmpty {
                    discoverKeys()
                }
            }
        }
        .onAppear {
            // Auto-discover if YubiKey is already connected when view loads
            if connectionManager.connectionState.isConnected && !isDiscovering && discoveredKeys.isEmpty {
                discoverKeys()
            }
        }
        .onDisappear {
            // Don't leave a wired connect attempt polling after the user leaves
            // this screen — the SDK's USBSmartCardConnection() loop would
            // otherwise keep running until the (now long) wired timeout fires.
            if connectionManager.connectionState.connectingTransport != nil {
                connectionManager.cancelPendingConnection()
            }
            discoverTask?.cancel()
            discoverTask = nil
        }
    }

    /// Rows for the key shown in the status section. A later tap with another
    /// YubiKey must not leave the first key's slots listed under it.
    private var listedKeys: [DiscoveredYubiKeyKey] {
        guard let serial = connectionManager.lastReadDevice?.serial else { return discoveredKeys }
        return discoveredKeys.filter { $0.yubiKeySerial == serial }
    }

    private var canRunPIVActions: Bool {
        switch connectionManager.connectionState {
        case .connected:
            return true
        case .disconnected, .error:
            return connectionManager.lastReadDevice != nil
        case .connecting, .waitingForDevice, .authenticating, .signing:
            return false
        }
    }

    /// The saved key holding this slot's public key, if any.
    private func savedKey(for key: DiscoveredYubiKeyKey) -> SSHKey? {
        guard key.state == .available else { return nil }
        let matches = keyManager.savedKeys.filter { $0.fingerprint == key.fingerprint }
        return matches.first { $0.yubiKeyInfo?.serialNumber == key.yubiKeySerial } ?? matches.first
    }

    private struct SavedKeyGroup: Identifiable {
        let serial: UInt32
        let keys: [SSHKey]
        var id: UInt32 { serial }
        var hasHybridKey: Bool { keys.contains { $0.yubiKeyInfo?.algorithm.isHybrid == true } }
    }

    /// Saved keys by YubiKey, in slot order. The YubiKey last read comes first.
    /// Keys already listed as being on it are left out.
    private var savedKeyGroups: [SavedKeyGroup] {
        let current = connectionManager.lastReadDevice?.serial
        let listed = Set(listedKeys.compactMap { savedKey(for: $0)?.id })
        let bySerial = Dictionary(grouping: keyManager.savedKeys.filter { $0.yubiKeyInfo != nil && !listed.contains($0.id) }) {
            $0.yubiKeyInfo?.serialNumber ?? 0
        }
        return bySerial.map { serial, keys in
            SavedKeyGroup(serial: serial, keys: keys.sorted {
                let slots = ($0.yubiKeyInfo?.pivSlot?.rawValue ?? "", $1.yubiKeyInfo?.pivSlot?.rawValue ?? "")
                return slots.0 == slots.1 ? $0.createdDate < $1.createdDate : slots.0 < slots.1
            })
        }
        .sorted { ($0.serial == current ? 0 : 1, $0.serial) < ($1.serial == current ? 0 : 1, $1.serial) }
    }

    // MARK: - Status Card

    private struct ShownDevice {
        let formFactor: FormFactor
        let firmware: String?
        let serial: UInt32
        let method: YubiKeyConnectionMethod
        let isConnected: Bool
    }

    /// The connected key, or the one last read over NFC, whose sessions end
    /// after each operation.
    private var shownDevice: ShownDevice? {
        if case .connected(let serial, let method) = connectionManager.connectionState {
            return ShownDevice(
                formFactor: connectionManager.connectedFormFactor ?? .unknown,
                firmware: connectionManager.connectedFirmwareVersion,
                serial: serial, method: method, isConnected: true
            )
        }
        if !connectionManager.connectionState.isBusy,
           let device = connectionManager.lastReadDevice, device.method == .nfc {
            return ShownDevice(
                formFactor: device.formFactor, firmware: device.firmwareVersion,
                serial: device.serial, method: .nfc, isConnected: false
            )
        }
        return nil
    }

    /// With nothing connected, the kind of YubiKey the saved keys are on, when they agree.
    private var expectedFormFactor: FormFactor {
        let known = Set(keyManager.savedKeys.compactMap(\.yubiKeyInfo?.formFactor)).subtracting([.unknown])
        return known.count == 1 ? known.first ?? .unknown : .unknown
    }

    private var statusCard: some View {
        let device = shownDevice
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                SecurityKeyTurntable(
                    shape: (device?.formFactor ?? expectedFormFactor).keyShape,
                    scale: 19,
                    isActive: connectionManager.connectionState.connectingTransport != nil,
                    trigger: device != nil
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text((device?.formFactor ?? .unknown).displayName)
                        .font(.title3.weight(.semibold))
                    HStack(spacing: 6) {
                        Circle()
                            .themedForeground(statusColor(device), minimum: 3)
                            .frame(width: 8, height: 8)
                        Text(statusText(device))
                            .font(.subheadline)
                            .themedForeground(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)

                Spacer(minLength: 0)
                if isDiscovering, connectionManager.connectionState.connectingTransport == nil {
                    ProgressView()
                }
            }

            if let device {
                FlowLayout(spacing: 6) {
                    KeyStatusChip.serial(device.serial)
                    if let firmware = device.firmware {
                        KeyStatusChip(title: String(localized: "Firmware \(firmware)", comment: "YubiKey chip: firmware version"),
                                      systemImage: "cpu")
                    }
                    if device.isConnected {
                        KeyStatusChip(title: device.method.displayName, systemImage: device.method.iconName)
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { transportButtons }
                VStack(spacing: 8) { transportButtons }
            }
            .buttonStyle(KeyActionButtonStyle(tint: sheetThemeColors?.accentColor ?? .accentColor, minHeight: 36))

            if let device, !device.isConnected {
                Text("Actions below ask you to hold the key to your iPhone again.")
                    .font(.caption)
                    .themedForeground(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func statusColor(_ device: ShownDevice?) -> Color {
        guard let device else { return connectionManager.connectionState.statusColor }
        return device.isConnected ? .green : .blue
    }

    private func statusText(_ device: ShownDevice?) -> String {
        guard let device else { return connectionManager.connectionState.displayString }
        return device.isConnected
            ? String(localized: "Connected", comment: "YubiKey connection status")
            : String(localized: "Read via NFC", comment: "YubiKey connection status")
    }

    private var transports: [YubiKeyConnectionMethod] {
        [.nfc, .usbc, .lightning].filter(connectionManager.availableTransports.contains)
    }

    private var transportButtons: some View {
        ForEach(transports, id: \.self) { transport in
            transportButton(transport)
        }
    }

    @ViewBuilder
    private func transportButton(_ transport: YubiKeyConnectionMethod) -> some View {
        if case .connected(_, transport) = connectionManager.connectionState {
            Button {
                connectionManager.disconnect()
                discoveredKeys = []
            } label: {
                transportLabel(String(localized: "Disconnect"), systemImage: "eject")
            }
        } else if connectionManager.connectionState.connectingTransport == transport {
            Button(action: cancelConnect) {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Cancel")
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 10)
            }
        } else {
            Button {
                selectedTransport = transport
                connectAndDiscover(preferredMethod: transport)
            } label: {
                transportLabel(transport.connectTitle, systemImage: transport.iconName)
            }
        }
    }

    private func transportLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title)
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 6)
    }

    private func connectAndDiscover(preferredMethod: YubiKeyConnectionMethod? = nil) {
        // If a previous attempt is still running, cancel it before starting a new one.
        // The connection manager also cancels its in-flight wired attempt, but
        // dropping the view-side Task here keeps isDiscovering accurate.
        discoverTask?.cancel()

        isDiscovering = true
        discoveredKeys = []
        discoverRun += 1
        let run = discoverRun

        discoverTask = Task {
            defer { if run == discoverRun { isDiscovering = false } }
            // Held from connect to the NFC close, so no other operation shares
            // or ends this session. A previous attempt still waiting for a
            // wired key gives way.
            guard await connectionManager.beginExclusiveUse(preemptingPendingConnect: true) else { return }
            defer { connectionManager.endExclusiveUse() }
            do {
                try Task.checkCancellation()
                try await connectionManager.connect(preferredMethod: preferredMethod)
                try Task.checkCancellation()
                try await discoverKeysAsync()
                // Close NFC session when done (safe to call for non-NFC connections)
                #if os(iOS) && !os(visionOS)
                if case .connected(_, .nfc) = connectionManager.connectionState {
                    await connectionManager.closeNFCSession(withMessage: "Done. Remove your YubiKey.")
                }
                #endif
            } catch {
                // Don't show an alert for explicit cancellations — the user
                // either tapped to cancel or moved to another transport.
                if let yk = error as? YubiKeyError, case .userCancelled = yk {
                    // suppress
                } else if error is CancellationError {
                    // suppress
                } else {
                    errorMessage = error.localizedDescription
                    showingError = true
                }
                // Close NFC with error message if applicable
                #if os(iOS) && !os(visionOS)
                if case .connected(_, .nfc) = connectionManager.connectionState {
                    await connectionManager.closeNFCSession(withError: error.localizedDescription)
                }
                #endif
            }
        }
    }

    private func cancelConnect() {
        connectionManager.cancelPendingConnection()
        discoverTask?.cancel()
        isDiscovering = false
    }

    /// Show a key just written to a slot without reading the YubiKey again:
    /// over NFC the operation's session has already ended. Rows listed from
    /// another YubiKey are dropped; the write may have used a different key.
    private func showKeyInSlot(_ key: DiscoveredYubiKeyKey) {
        discoveredKeys.removeAll { $0.slot == key.slot || $0.yubiKeySerial != key.yubiKeySerial }
        discoveredKeys.append(key)
        discoveredKeys.sort { ($0.slot?.rawValue ?? "") < ($1.slot?.rawValue ?? "") }
    }

    private func discoverKeys() {
        isDiscovering = true
        discoverRun += 1
        let run = discoverRun

        Task {
            defer { if run == discoverRun { isDiscovering = false } }
            // Waits behind an operation that is using the connection.
            guard await connectionManager.beginExclusiveUse() else { return }
            defer { connectionManager.endExclusiveUse() }
            do {
                try await discoverKeysAsync()
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func discoverKeysAsync() async throws {
        guard case .connected(let serial, _) = connectionManager.connectionState else {
            throw YubiKeyError.notConnected
        }

        let discovery = YubiKeyKeyDiscovery()

        // Discover PIV keys (pass serial so it's captured in discovered keys)
        let pivKeys = try await discovery.discoverPIVKeys(yubiKeySerial: serial)
        discoveredKeys = pivKeys
        // Saved keys have no Import button, so bring their policies up to date here.
        for key in pivKeys where key.state == .available {
            guard let slot = key.slot, savedKey(for: key)?.yubiKeyInfo?.pivSlot == slot else { continue }
            keyManager.updateYubiKeyPolicies(
                serial: serial, slot: slot, pinPolicy: key.pinPolicy, touchPolicy: key.touchPolicy
            )
        }
    }

    private func importKey(_ key: DiscoveredYubiKeyKey, name: String) {
        Task {
            do {
                guard listedKeys.contains(where: { $0.id == key.id && $0.state == .available }) else {
                    throw YubiKeyError.importFailed("This slot changed. Select the key again.")
                }
                let discovery = YubiKeyKeyDiscovery()
                // Use serial from discovered key (captured during discovery)
                // so import works even after NFC session is closed
                _ = try discovery.importKey(key, name: name, yubiKeySerial: key.yubiKeySerial)
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func deleteKeys(at indexSet: IndexSet, from keys: [SSHKey]) {
        for index in indexSet {
            let key = keys[index]
            do {
                try keyManager.deleteKey(id: key.id)
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func changePIN(oldPIN: String, newPIN: String) {
        guard let serial = pinChangeSerial else {
            errorMessage = YubiKeyError.notConnected.localizedDescription
            showingError = true
            return
        }
        isChangingPIN = true

        Task {
            defer { isChangingPIN = false }

            do {
                let signer = YubiKeySigner.shared
                try await signer.changePIN(oldPIN: oldPIN, newPIN: newPIN, expectedSerial: serial)
                // PIN changed successfully - no need to show additional UI
            } catch YubiKeyError.userCancelled {
                // Dismissing the NFC sheet needs no alert.
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func requestDeletion(_ key: DiscoveredYubiKeyKey) {
        keyToDelete = key
        showingDeleteConfirmation = true
    }

    private func deleteKeyFromYubiKey(_ key: DiscoveredYubiKeyKey) {
        guard key.canConfirmRemoval(in: listedKeys) else {
            errorMessage = String(localized: "The slot changed. Refresh PIV Keys and try again.")
            showingError = true
            return
        }
        guard let slot = key.slot else {
            errorMessage = "Cannot delete this key - no PIV slot specified"
            showingError = true
            return
        }

        isDeletingKey = true

        Task {
            defer { isDeletingKey = false }

            do {
                let slotManager = YubiKeySlotManager()
                let result = try await slotManager.deleteKey(
                    in: slot, expectedSerial: key.yubiKeySerial,
                    expectedSPKI: key.hardwareSPKI, expectedHybrid: key.algorithm.isHybrid,
                    cleanupOnly: key.state == .needsCleanup
                )

                var warnings: [String] = []
                switch result {
                case .complete:
                    discoveredKeys.removeAll { $0.id == key.id }
                case .cleanupRequired(let reason):
                    if let index = discoveredKeys.firstIndex(where: { $0.id == key.id }) {
                        discoveredKeys[index].state = .needsCleanup
                    }
                    warnings.append(String(localized: "The private key is gone. Use Clean Up Slot to remove the remaining slot data. \(reason)"))
                }

                // Also remove from SSHKeyManager if imported
                // Find any SSHKey that references this slot and serial
                let matchingKeys = keyManager.savedKeys.filter { sshKey in
                    guard let info = sshKey.yubiKeyInfo else { return false }
                    return info.serialNumber == key.yubiKeySerial && info.pivSlot == slot
                        && sshKey.publicKeyBlob == key.publicKeyData
                }

                for matchingKey in matchingKeys {
                    do {
                        try keyManager.deleteKey(id: matchingKey.id)
                    } catch {
                        warnings.append(String(localized: "The private key is gone, but its saved reference could not be removed. \(error.localizedDescription)"))
                    }
                }
                if !warnings.isEmpty {
                    errorMessage = warnings.joined(separator: "\n")
                    showingError = true
                }
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    // MARK: - Helper Properties

    private var overlayMessage: String {
        if isChangingPIN { return "Changing PIV PIN..." }
        if isDeletingKey { return "Deleting key..." }
        return "Working..."
    }
}

// MARK: - Supporting Views

/// Algorithm badge, name and facts of a key in a PIV slot.
private struct PIVKeyLabel: View {
    let name: String
    let algorithm: YubiKeyAlgorithm
    let slot: PIVSlot?
    let requiresPIN: Bool
    let requiresTouch: Bool

    var body: some View {
        KeyLabel(badge: algorithm.badgeParts) {
            Text(name)
        } detail: {
            KeyChips(chips: chips)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenDescription)
    }

    private var chips: [KeyStatusChip] {
        var chips: [KeyStatusChip] = []
        if let slot { chips.append(.slot(slot)) }
        if requiresPIN { chips.append(KeyStatusChip(title: String(localized: "PIN"), systemImage: "lock.fill")) }
        if requiresTouch { chips.append(KeyStatusChip(title: String(localized: "Touch"), systemImage: "hand.tap.fill")) }
        return chips
    }

    private var spokenDescription: String {
        var parts = [name, algorithm.displayName]
        if let roles = algorithm.signingRoles { parts.append(roles.spokenDescription) }
        if let slot { parts.append(slot.displayName) }
        if requiresPIN { parts.append(String(localized: "PIN required")) }
        if requiresTouch { parts.append(String(localized: "Touch required")) }
        return parts.joined(separator: ", ")
    }
}

struct DiscoveredKeyRow: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @Environment(\.dynamicTypeSize) private var typeSize
    let key: DiscoveredYubiKeyKey
    let savedKey: SSHKey?
    let onImport: (String) -> Void

    @State private var keyName: String = ""
    @State private var showingImportSheet = false

    var body: some View {
        Group {
            if let savedKey {
                NavigationLink {
                    SSHKeyDetailView(key: savedKey)
                        .settingsCloseItem()
                } label: {
                    label(name: savedKey.badgedName, slot: key.slot)
                }
            } else {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    // Named after its slot until it is imported.
                    label(name: key.slot?.displayName ?? key.suggestedName, slot: nil)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Import") { showingImportSheet = true }
                        .buttonStyle(.bordered)
                        .fixedSize()
                }
            }
        }
        .sheet(isPresented: $showingImportSheet) {
            NavigationStack {
                Form {
                    TextField("Key Name", text: $keyName)
                        .themedRow()

                    Section {
                        LabeledContent("Algorithm", value: key.algorithm.displayName)
                            .themedRow()
                        if let roles = key.algorithm.signingRoles {
                            HybridSigningView(roles: roles, detailed: true)
                                .themedRow()
                        }
                        if let slot = key.slot {
                            LabeledContent("PIV Slot", value: slot.displayName)
                                .themedRow()
                        }
                        LabeledContent("Fingerprint") {
                            Text(formatFingerprint(key.fingerprint))
                                .font(.caption)
                                .fontDesign(.monospaced)
                        }
                        .themedRow()
                        if let pinPolicy = key.pinPolicy {
                            LabeledContent("PIN", value: pinPolicy.displayName)
                                .themedRow()
                        } else {
                            LabeledContent("PIN") { Text("Unknown (ask every use)") }
                                .themedRow()
                        }
                        if let touchPolicy = key.touchPolicy {
                            LabeledContent("Touch", value: touchPolicy.displayName)
                                .themedRow()
                        }
                    }
                }
                .themedList()
                .onAppear {
                    keyName = key.suggestedName
                }
                .navigationTitle("Import Key")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        PanelBarButton.close("Cancel") { showingImportSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        PanelBarButton.confirm("Import") {
                            onImport(keyName)
                            showingImportSheet = false
                        }
                        .disabled(keyName.isEmpty)
                    }
                }
            }
            .presentationDetents(key.algorithm.isHybrid ? [.large] : [.medium])
            .themedSubSheet(sheetThemeColors)
        }
    }

    private func label(name: String, slot: PIVSlot?) -> some View {
        PIVKeyLabel(
            name: name,
            algorithm: key.algorithm,
            slot: slot,
            requiresPIN: key.requiresPIN,
            requiresTouch: key.touchPolicy.map { $0.resolved != .never } ?? false
        )
    }

    private func formatFingerprint(_ fingerprint: String) -> String {
        // Format as colon-separated pairs
        var result = ""
        for (index, char) in fingerprint.prefix(32).enumerated() {
            if index > 0 && index % 2 == 0 {
                result += ":"
            }
            result.append(char)
        }
        return result.uppercased() + "..."
    }
}

struct YubiKeyKeyRow: View {
    let key: SSHKey

    var body: some View {
        if let info = key.yubiKeyInfo {
            PIVKeyLabel(
                name: key.badgedName,
                algorithm: info.algorithm,
                slot: info.pivSlot,
                requiresPIN: info.pinPolicy.requiresPIN,
                requiresTouch: info.touchPolicy.map { $0.resolved != .never } ?? false
            )
        }
    }
}

// MARK: - Generate Key View

struct GenerateYubiKeyKeyView: View {
    let onGenerated: ([GeneratedYubiKeyKey], [DiscoveredYubiKeyKey]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    var connectionManager = YubiKeyConnectionManager.shared

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var makeSet = false
    @State private var agentCompatibility = false
    private var canUseAgentIssuer: Bool {
        makeSet || selectedSlot.supportsAgentIssuer(for: selectedAlgorithm)
    }
    @State private var pin = ""
    private var plan: [(slot: PIVSlot, algorithm: YubiKeyAlgorithm)] {
        makeSet ? YubiKeyAlgorithm.recommendedSet(firmware: connectionManager.lastReadDevice?.firmwareVersion ?? "")
                : [(selectedSlot, selectedAlgorithm)]
    }
    private var needsPIN: Bool { plan.contains { $0.algorithm.isHybrid } }
    private var firmwareLacksHybrid87: Bool {
        guard let device = connectionManager.lastReadDevice,
              let version = Version(device.firmwareVersion) else { return false }
        return !YubiKeyAlgorithm.supportsHybrid87(version)
    }
    private var resolvedPIN: YubiKeyPINPolicy {
        pinPolicy.resolved(
            for: makeSet ? .retired1 : selectedSlot,
            onFIPSKey: connectionManager.lastReadDevice?.requiresPIVPIN == true
        )
    }

    @State private var selectedSlot: PIVSlot = .authentication
    @State private var selectedAlgorithm: YubiKeyAlgorithm = .ecdsaP256
    @State private var pinPolicy: YubiKeyPINPolicy = .slotDefault
    @State private var touchPolicy: YubiKeyTouchPolicy = .slotDefault
    @State private var keyName: String = ""
    @State private var isGenerating = false
    @State private var errorMessage: String?
    @State private var showingError = false
    @State private var showingOverwriteWarning = false
    /// YubiKey and slot named by the overwrite confirmation.
    @State private var confirmedTarget: YubiKeyWriteTarget?
    /// The generation in flight, cancelled when the sheet goes away so one
    /// still waiting for the key never overwrites a slot after dismissal.
    @State private var generateTask: Task<Void, Never>?
    /// Generation will reach the key over NFC, where RSA-4096 never completes.
    @State private var willUseNFC = false

    // Ed25519 needs firmware 5.7+, ML-DSA 6.0+. ML-DSA stays listed while the
    // firmware is unknown; generation rejects it on older keys.
    private var supportedAlgorithms: [YubiKeyAlgorithm] {
        var classic: [YubiKeyAlgorithm] = [.ecdsaP256, .ecdsaP384, .ed25519, .rsa2048, .rsa4096]
        if willUseNFC { classic.removeAll { $0 == .rsa4096 } }
        if !firmwareLacksHybrid87 { classic.append(.hybrid87) }
        let device = connectionManager.lastReadDevice
        if device == nil || YubiKeyAlgorithm.recommendedSet(firmware: device?.firmwareVersion ?? "").contains(where: { $0.algorithm == .hybrid44 }) {
            classic.append(.hybrid44)
        }
        if let major = connectionManager.lastReadDevice?.firmwareMajor, major < 6 { return classic }
        return classic + [.nativeHybrid44, .mldsa44, .mldsa65, .mldsa87]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Recommended key set", isOn: $makeSet)
                        .themedRow()
                    if !makeSet {
                        Picker("PIV Slot", selection: $selectedSlot) {
                            ForEach(PIVSlot.allCases, id: \.self) { slot in
                                Text(slot.displayName).tag(slot)
                            }
                        }
                        .themedRow()

                        Menu {
                            Picker("Algorithm", selection: $selectedAlgorithm) {
                                ForEach(supportedAlgorithms, id: \.self) { algo in
                                    Text(algo.selectionLabel).tag(algo)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            LabeledContent {
                                HStack(spacing: 4) {
                                    Text(selectedAlgorithm.displayName)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption.weight(.medium))
                                        .accessibilityHidden(true)
                                }
                                .themedDetail()
                            } label: {
                                Text("Algorithm").foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .themedRow()
                    }
                    if makeSet || needsPIN {
                        ForEach(plan, id: \.slot) { entry in
                            VStack(alignment: .leading, spacing: 10) {
                                let layout = typeSize.isAccessibilitySize
                                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                                layout {
                                    Text(entry.algorithm.sshKeyTypeString)
                                        .font(.subheadline.monospaced().weight(.semibold))
                                    if !typeSize.isAccessibilitySize { Spacer() }
                                    Text("Slot \(entry.slot.shortName)")
                                        .font(.caption)
                                        .themedDetail()
                                }
                                if let roles = entry.algorithm.signingRoles {
                                    HybridSigningView(roles: roles)
                                } else {
                                    HybridSigningView(hardwareOnly: "ECDSA P-384")
                                }
                            }
                            .padding(.vertical, 4)
                            .themedRow()
                        }
                    }
                    if needsPIN {
                        SecureField("Current PIV PIN", text: $pin)
                            .securityKeyPINContent()
                            .themedRow()
                        if !pin.isEmpty && !PIVPIN.isValid(pin) {
                            Text("Use 6–8 characters, up to 8 UTF-8 bytes.")
                                .font(.caption)
                                .themedForeground(.orange)
                                .themedRow()
                        }
                    }
                } header: {
                    Text("Key Settings")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if needsPIN {
                            Text("Hybrid keys require both signatures. The hardware key stays on your YubiKey. rootshell decrypts the PIN-protected software seed in memory to sign.")
                            if makeSet {
                                Text("Use the hardware-only key for servers without hybrid support.")
                            }
                            if !resolvedPIN.requiresPIN {
                                Text("Hybrid keys require a PIN policy other than Never.").themedForeground(.orange)
                            }
                        } else {
                            Text("The private key will be generated on the YubiKey and never leaves the device.")
                        }
                        if firmwareLacksHybrid87 {
                            Text("ML-DSA-87 + P-384 requires YubiKey firmware 5.4.3 or later.")
                        }
                        if willUseNFC {
                            Text("RSA-4096 isn't offered over NFC because the YubiKey can't finish generating it on NFC power. Connect it with USB-C to generate one.")
                        }
                        if !makeSet && selectedAlgorithm == .ed25519 {
                            Text("Note: Ed25519 requires YubiKey firmware 5.7 or later.")
                                .themedForeground(.orange)
                        }
                        if !makeSet && selectedAlgorithm.mldsaParameterSet != nil {
                            Text("Note: ML-DSA requires YubiKey firmware 6.0 or later, and the server must accept \(selectedAlgorithm.sshKeyTypeString) keys.")
                                .themedForeground(.orange)
                        }
                    }
                }

                if canUseAgentIssuer {
                    Section {
                        Toggle("yubikey-agent compatibility", isOn: $agentCompatibility)
                            .themedRow()
                    } footer: {
                        Text("Lets yubikey-agent 0.2 discover these keys in retired slots. It treats them as its own during setup. Only newly generated keys are affected.")
                    }
                }

                YubiKeyUsagePolicySection(slot: makeSet ? .retired1 : selectedSlot, pinPolicy: $pinPolicy, touchPolicy: $touchPolicy)

                Section {
                    TextField("Key Name", text: $keyName)
                        .themedRow()
                } header: {
                    Text("Name")
                } footer: {
                    Text("A friendly name to identify this key in SSH connections.")
                }

                Section {
                    if !makeSet && !needsPIN {
                        LabeledContent(selectedSlot.shortName, value: selectedAlgorithm.sshKeyTypeString)
                            .themedRow()
                    }
                    LabeledContent("PIN", value: resolvedPIN.displayName)
                        .themedRow()
                    LabeledContent("Touch", value: touchPolicy.resolved.displayName)
                        .themedRow()
                } header: {
                    Text("Summary")
                }
            }
            .themedList()
            .task {
                willUseNFC = await connectionManager.willUseNFC()
                if !supportedAlgorithms.contains(selectedAlgorithm) {
                    selectedAlgorithm = .ecdsaP256
                }
            }
            .navigationTitle("New Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel") {
                        generateTask?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Generate") {
                        confirmGenerate()
                    }
                    .disabled(keyName.isEmpty || isGenerating || (needsPIN && (!PIVPIN.isValid(pin) ||
                        !resolvedPIN.requiresPIN)))
                }
            }
            .alert("Overwrite Existing Key?", isPresented: $showingOverwriteWarning, presenting: confirmedTarget) { target in
                Button("Cancel", role: .cancel) {}
                Button("Generate", role: .destructive) {
                    generateKey(on: target)
                }
            } message: { target in
                if makeSet {
                    Text("Generate keys in retired slots \(plan.map { $0.slot.shortName }.joined(separator: ", ")) on YubiKey \(String(target.serial))? Setup stops for detected keys. Older firmware may not detect keys without certificates. Any undetected key in these slots will be permanently replaced.")
                } else {
                    Text("If a key already exists in \(target.slot.displayName) on YubiKey \(String(target.serial)), it will be permanently replaced. This cannot be undone.")
                }
            }
            .alert("Error", isPresented: $showingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? String(localized: "Unknown error", comment: "Generic error fallback message"))
            }
            .overlay {
                if isGenerating {
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView()
                            .scaleEffect(1.5)
                        Text("Generating key on YubiKey...")
                            .font(.headline)
                        Text("This may take a moment for RSA keys")
                            .font(.caption)
                            .themedForeground(.secondary)
                    }
                    .padding(32)
                    .background(.regularMaterial)
                    .cornerRadius(16)
                }
            }
        }
        .onDisappear {
            generateTask?.cancel()
        }
    }

    /// Name the YubiKey and slot in the overwrite confirmation; generation is
    /// then bound to both.
    private func confirmGenerate() {
        do {
            confirmedTarget = YubiKeyWriteTarget(
                serial: try connectionManager.confirmableSerial(),
                slot: makeSet ? .retired1 : selectedSlot
            )
            showingOverwriteWarning = true
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func generateKey(on target: YubiKeyWriteTarget) {
        let entries = plan
        let requiresEmptySlots = makeSet
        let useAgentIssuer = canUseAgentIssuer && agentCompatibility
        let suppliedPIN = needsPIN ? pin : nil
        pin = ""
        isGenerating = true

        generateTask = Task {
            // Held from connect to the NFC close, so no other operation shares
            // or ends this session.
            guard await connectionManager.beginExclusiveUse(preemptingPendingConnect: true) else {
                // The sheet was dismissed while this was queued.
                isGenerating = false
                return
            }
            defer { connectionManager.endExclusiveUse() }

            do {
                try Task.checkCancellation()
                // NFC sessions end after each operation; reconnect on demand. The
                // generator refuses any YubiKey but the confirmed one.
                try await connectionManager.connect()

                try Task.checkCancellation()

                let generator = YubiKeyKeyGenerator()
                let name = keyName
                let pinPolicy = pinPolicy
                let touchPolicy = touchPolicy
                let generated: [GeneratedYubiKeyKey]
                do {
                    if requiresEmptySlots {
                        try await generator.checkEmptySlots(entries.map(\.slot), serial: target.serial)
                    }
                    generated = try await YubiKeyWriteTarget.writeEach(
                        serial: target.serial, entries: entries
                    ) { slotTarget, algorithm in
                        try await generator.generateKey(
                            on: slotTarget, algorithm: algorithm, name: name,
                            pinPolicy: pinPolicy, touchPolicy: touchPolicy,
                            pin: algorithm.isHybrid ? suppliedPIN : nil,
                            yubikeyAgentCompatibility: useAgentIssuer
                        )
                    }
                } catch {
                    #if os(iOS) && !os(visionOS)
                    if case .connected(_, .nfc) = connectionManager.connectionState {
                        await connectionManager.closeNFCSession(withError: error.localizedDescription)
                    }
                    #endif
                    throw error
                }
                #if os(iOS) && !os(visionOS)
                if case .connected(_, .nfc) = connectionManager.connectionState {
                    await connectionManager.closeNFCSession(withMessage: "Generation complete. Remove your YubiKey.")
                }
                #endif

                try Task.checkCancellation()
                // Import the key automatically
                let discovery = YubiKeyKeyDiscovery()
                let discovered = try generated.map { key in
                    let reference = DiscoveredYubiKeyKey(
                        yubiKeySerial: target.serial, slot: key.slot, algorithm: key.algorithm,
                        publicKeyData: key.publicKeyData, fingerprint: key.fingerprint,
                        hardwareSPKI: key.hardwareSPKI, state: .available,
                        pinPolicy: key.pinPolicy, touchPolicy: key.touchPolicy
                    )
                    let label = generated.count == 1 ? name : "\(name) — \(key.algorithm.displayName)"
                    _ = try discovery.importKey(reference, name: label, yubiKeySerial: target.serial)
                    return reference
                }
                onGenerated(generated, discovered)
            } catch {
                // No alert for a generation the user dismissed.
                if !Task.isCancelled {
                    errorMessage = error.localizedDescription
                    showingError = true
                }
            }
            isGenerating = false
        }
    }
}

// MARK: - Generated Key Result View

struct GeneratedKeyResultView: View {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    let keys: [GeneratedYubiKeyKey]
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 48))
                            .themedForeground(.green)

                        Text(keys.count == 1 ? "Key ready" : "Key set ready")
                            .font(.headline)

                        Text("Copy the strongest key your server supports into its authorized_keys file.")
                            .font(.subheadline)
                            .themedForeground(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .themedRow()
                }

                ForEach(keys, id: \.slot) { key in
                    Section {
                        if let roles = key.algorithm.signingRoles {
                            HybridSigningView(roles: roles, detailed: true)
                                .themedRow()
                        } else if keys.count > 1 {
                            HybridSigningView(hardwareOnly: "ECDSA P-384").themedRow()
                        }
                        HStack {
                            Text("OpenSSH public key")
                            Spacer()
                            CopyButton(text: key.sshPublicKeyString, label: String(localized: "Copy"), isBordered: true)
                        }
                        .themedRow()
                        DisclosureGroup("Key details") {
                            LabeledContent("Slot", value: key.slot.displayName)
                            LabeledContent("PIN", value: key.pinPolicy.displayName)
                            LabeledContent("Touch", value: key.touchPolicy.displayName)
                            LabeledContent("Fingerprint") {
                                Text(formatFingerprint(key.fingerprint))
                                    .font(.caption.monospaced())
                            }
                            Text(key.sshPublicKeyString)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                        .themedRow()
                    } header: {
                        Text(key.algorithm.sshKeyTypeString)
                    }
                }
            }
            .themedList()
            .navigationTitle(keys.count == 1 ? "Key Generated" : "Keys Generated")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Done") { onDismiss() }
                }
            }
        }
    }

    private func formatFingerprint(_ fingerprint: String) -> String {
        var result = ""
        for (index, char) in fingerprint.prefix(32).enumerated() {
            if index > 0 && index % 2 == 0 {
                result += ":"
            }
            result.append(char)
        }
        return "SHA256:" + result.uppercased()
    }
}

// MARK: - State Extensions

private extension YubiKeyConnectionMethod {
    var connectTitle: String {
        switch self {
        case .nfc: String(localized: "Scan with NFC", comment: "YubiKey: connect button")
        case .usbc: String(localized: "Connect USB-C", comment: "YubiKey: connect button")
        case .lightning: String(localized: "Connect Lightning", comment: "YubiKey: connect button")
        }
    }
}

extension YubiKeyConnectionState {
    var statusColor: Color {
        switch self {
        case .disconnected: return .gray
        case .connecting, .waitingForDevice: return .orange
        case .connected: return .green
        case .authenticating, .signing: return .blue
        case .error: return .red
        }
    }

    var displayString: String {
        switch self {
        case .disconnected:
            return String(localized: "Not Connected", comment: "YubiKey connection status")
        case .connecting(let method):
            return String(localized: "Connecting via \(method.displayName)...", comment: "YubiKey connection status")
        case .waitingForDevice(let transport):
            return String(localized: "Insert your \(transport.displayName) YubiKey...", comment: "YubiKey connection status")
        case .connected(let serial, let method):
            return String(localized: "Connected (SN: \(serial)) via \(method.displayName)", comment: "YubiKey connection status")
        case .authenticating:
            return String(localized: "Authenticating...", comment: "YubiKey connection status")
        case .signing:
            return String(localized: "Signing...", comment: "YubiKey connection status")
        case .error(let msg):
            return String(localized: "Error: \(msg)", comment: "YubiKey connection status")
        }
    }
}

#Preview {
    NavigationStack {
        YubiKeyManagementView()
    }
}
