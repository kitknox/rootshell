#if os(iOS) && (!targetEnvironment(macCatalyst) || STANDALONE)
import CryptoKit
import SwiftUI
import UIKit
import os

/// A single explicit PIN submission per operation. Never cache or automatically
/// retry a PIN, including when several connections start together.
nonisolated extension NativeSecurityKey {
    private static let occupied = OSAllocatedUnfairLock(initialState: false)

    static func perform<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        guard occupied.withLock({ busy in
            if busy { return false }
            busy = true
            return true
        }) else { throw SecurityKeyFailure.busy }
        defer { occupied.withLock { $0 = false } }
        try Task.checkCancellation()
        return try await operation()
    }
}

extension NativeSecurityKey: ExternalAgentSignatureProvider {
    /// Async callers retain ownership of the prompt and transport. The
    /// synchronous NIOSSH protocol is the only path that needs a semaphore.
    nonisolated func signInteractively(_ data: Data) async throws -> Data {
        try await Self.perform {
            try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    try await NativeSigningPrompt().sign(key: self, data: data)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(90))
                    throw SecurityKeyFailure.timeout
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw SecurityKeyFailure.cancelled }
                return result
            }
        }
    }

    nonisolated func signBlob(keyBlob: Data, data: Data, flags: UInt32) throws -> Data {
        guard keyBlob == publicKey, !Thread.isMainThread else { throw SecurityKeyFailure.invalid }
        let semaphore = DispatchSemaphore(value: 0)
        let answer = OSAllocatedUnfairLock<Result<Data, Error>?>(initialState: nil)
        let task = Task.detached {
            defer { semaphore.signal() }
            do {
                let signature = try await signInteractively(data)
                answer.withLock { $0 = .success(signature) }
            } catch {
                answer.withLock { $0 = .failure(error) }
            }
        }
        guard semaphore.wait(timeout: .now() + 90) == .success, let result = answer.withLock({ $0 }) else {
            task.cancel()
            throw SecurityKeyFailure.timeout
        }
        return try result.get()
    }
}

struct NativeSecurityKeyView: View {
    private enum Mode { case create, find }

    @ObservedObject private var manager = SSHKeyManager.shared
    @State private var mode: Mode = .create
    @State private var name = ""
    #if targetEnvironment(macCatalyst)
    @State private var chooser = USBKeyChooser()
    @State private var device: NativeSecurityKey.Device?
    #endif
    @State private var pin = ""
    @State private var biometric = false
    @State private var algorithm: NativeSecurityKey.Algorithm = .ed25519
    @State private var residents: [NativeSecurityKey] = []
    @State private var selected: NativeSecurityKey?
    @State private var operation: Task<Void, Never>?
    @State private var interaction: NativeSecurityKey.Interaction = .working
    @FocusState private var focused: Field?
    private enum Field { case name, pin }
    @State private var error: String?
    @State private var saved: SSHKey?

    var body: some View {
        if let saved {
            SSHKeyDetailView(key: saved, justSaved: true)
        } else {
            Form {
                Section {
                    #if targetEnvironment(macCatalyst)
                    SecurityKeyIntro(
                        symbol: "cable.connector", title: "USB on Mac Standalone",
                        detail: "Connect your security key. If several are connected, choose one before entering its PIN."
                    )
                    #else
                    SecurityKeyIntro(
                        symbol: "wave.3.right", title: "NFC on iPhone",
                        detail: "Hold your key near the top of your iPhone when prompted."
                    )
                    #endif
                    Picker("Action", selection: $mode) {
                        Text("Create").tag(Mode.create)
                        Text("Import").tag(Mode.find)
                    }
                    .pickerStyle(.segmented)
                    .disabled(operation != nil)
                    .themedRow()
                }

                if mode == .find && !residents.isEmpty {
                    residentList
                } else {
                    if mode == .create { creationFields }
                    #if targetEnvironment(macCatalyst)
                    Section("USB Security Key") {
                        if let device {
                            USBKeyLabel(device: device).themedRow()
                        }
                        Button(action: chooseDevice) {
                            if device == nil { Text("Choose Security Key") }
                            else { Text("Change Security Key") }
                        }
                        .themedRow()
                    }
                    if device != nil {
                        verificationFields
                        actionSection
                    }
                    #else
                    verificationFields
                    actionSection
                    #endif
                }
            }
            .themedList()
            #if targetEnvironment(macCatalyst)
            .task {
                // Keep the single-key form ready without starting a touch request.
                if let devices = try? await SecurityKeyUSBConnection.devices(),
                   !Task.isCancelled, device == nil, operation == nil, devices.count == 1 {
                    device = devices[0]
                }
            }
            .disabled(operation != nil)
            .overlay {
                if !chooser.choices.isEmpty {
                    USBKeyPicker(chooser: chooser) { operation?.cancel() }
                } else if operation != nil {
                    SecurityKeyProgressOverlay(phase: interaction, details: device?.details ?? .init()) { operation?.cancel() }
                }
            }
            #endif
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("OpenSSH Security Key")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: mode) { resetSearch() }
            .onDisappear { pin = ""; operation?.cancel() }
            .alert("Security Key", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private var creationFields: some View {
        Section {
            SecurityKeyNameField(name: $name)
                .focused($focused, equals: .name)
                .submitLabel(biometric ? .done : .next)
                .onSubmit { focused = biometric ? nil : .pin }
            Picker(selection: $algorithm) {
                ForEach(NativeSecurityKey.Algorithm.allCases, id: \.self) { type in
                    Text(type.label).tag(type)
                }
            } label: {
                Label("Key Type", systemImage: "key.fill")
            }
            .themedRow()
        } header: {
            Text("New Resident Key")
        } footer: {
            Text("The key name is also stored on your security key.")
            switch algorithm {
            case .p384: Text("Choose P-384 only if your security key and server support P-384-SK.")
            case .ed25519: Text("Requires Ed25519-SK on your key and server. For older hardware, try P-256.")
            case .p256: Text("P-256 is a compatibility option for keys and servers without Ed25519-SK.")
            }
        }
        .disabled(operation != nil)
    }

    private var offersBiometrics: Bool {
        #if targetEnvironment(macCatalyst)
        device?.details.verifiesUser ?? true
        #else
        true
        #endif
    }

    private var verificationFields: some View {
        Section {
            if offersBiometrics {
            Picker("Verify With", selection: $biometric) {
                Text("FIDO2 PIN").tag(false)
                Text("Key Biometrics").tag(true)
            }
            .onChange(of: biometric) { pin = "" }
            .themedRow()
            }
            if !biometric {
                SecureField("Security Key PIN", text: $pin)
                    .securityKeyPINContent()
                    .focused($focused, equals: .pin)
                    .submitLabel(.go)
                    .onSubmit { startOperation() }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .themedRow()
            }
        } header: {
            Text("Verification")
        } footer: {
            if biometric {
                Text("Use the fingerprint sensor on your security key.")
            } else {
                Text("Enter your key’s PIN. rootshell never saves it or retries it automatically.")
            }
        }
        .disabled(operation != nil)
        .onChange(of: offersBiometrics) { _, offered in
            if !offered { biometric = false }
        }
    }

    private var actionSection: some View {
        Section {
            SecurityKeyAction(
                title: mode == .create ? "Create Resident Key" : "Find SSH Keys",
                progress: mode == .create ? "Creating key…" : "Finding keys…",
                busy: operation != nil
            ) { startOperation() }
            .disabled(!canStart)
            #if !targetEnvironment(macCatalyst)
            if operation != nil {
                Button("Cancel", role: .cancel) { operation?.cancel() }.themedRow()
            }
            #endif
        } footer: {
            if operation != nil {
                #if !targetEnvironment(macCatalyst)
                Text("Keep your key against your iPhone until the scan finishes.")
                #endif
            } else if mode == .create {
                Text("Uses one slot on the key. For post-quantum signing, choose an ML-DSA hybrid in Generate New Key.")
            } else {
                Text("Find resident OpenSSH keys created here or with ssh-keygen. Apple WebAuthn credentials are managed separately.")
            }
        }
    }

    @ViewBuilder private var residentList: some View {
        Section {
            ForEach(residents) { key in
                let exists = manager.savedKeys.contains { $0.publicKeyBlob == key.publicKey }
                Button {
                    selected = key
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(key.algorithm.label).font(.subheadline.weight(.medium))
                            Text(key.application).font(.caption).themedForeground(.secondary)
                            Text("SHA256:\(key.fingerprint)").font(.caption.monospaced())
                                .themedForeground(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if exists {
                            Text("Imported").font(.caption).themedForeground(.secondary)
                        } else {
                            Image(systemName: selected?.id == key.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(.tint)
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected?.id == key.id ? .isSelected : [])
                .disabled(exists)
                .themedRow()
            }
            Button("Scan Another Key") {
                resetSearch()
                #if targetEnvironment(macCatalyst)
                chooseDevice()
                #endif
            }.themedRow()
        } header: {
            Text("Resident SSH Keys")
        }
        if let selected {
            Section {
                SecurityKeyNameField(name: $name)
                Button("Import Key") { save(selected) }
                    .disabled(!SecurityKeyNameField.isValid(name))
                    .themedRow()
            } footer: {
                Text("Only the reference is saved on this device. The private key stays on your security key.")
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    private func chooseDevice() {
        guard operation == nil else { return }
        focused = nil
        pin = ""
        device = nil
        interaction = .working
        operation = Task {
            defer { operation = nil }
            do {
                device = try await NativeSecurityKey.perform { [chooser] in
                    try await chooser.choose()
                }
            } catch {
                if !Task.isCancelled, (error as? SecurityKeyFailure) != .cancelled {
                    self.error = error.localizedDescription
                }
            }
        }
    }
    #endif

    private func resetSearch() {
        residents = []
        selected = nil
        pin = ""
        name = ""
    }

    private func save(_ key: NativeSecurityKey) {
        let hash = SHA256.hash(data: key.publicKey).map { String(format: "%02x", $0) }.joined()
        var item = SSHKey(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                          keyType: .nativeFIDO2, fingerprint: hash, storageLevel: .deviceOnly, authRequirement: .none)
        item.publicKeyBlob = key.publicKey
        item.nativeFIDO2Info = NativeFIDO2Info(algorithm: key.algorithm.rawValue, handle: key.handle)
        do {
            try manager.saveLocalReference(item)
            pin = ""
            saved = item
        } catch {
            self.error = error.localizedDescription
            if mode == .create {
                self.error?.append(" " + String(localized: "The key was created. Use Import to save its reference."))
            }
        }
    }

    private var canStart: Bool {
        operation == nil && (biometric || !pin.isEmpty) && (mode == .find || SecurityKeyNameField.isValid(name))
    }

    private func startOperation() {
        guard canStart else {
            if operation == nil { focused = mode == .create && !SecurityKeyNameField.isValid(name) ? .name : .pin }
            return
        }
        #if targetEnvironment(macCatalyst)
        guard let device else { return }
        #else
        let device = NativeSecurityKey.Device()
        #endif
        focused = nil
        interaction = .working
        let update: NativeSecurityKey.Update = { interaction = $0 }
        let enroll = mode == .create
        let submittedPIN = biometric ? "" : pin
        let selectedAlgorithm = algorithm
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        pin = ""
        residents = []
        operation = Task {
            defer { operation = nil }
            let worker = Task.detached {
                try await NativeSecurityKey.perform {
                    if enroll {
                        return [try await NativeSecurityKey.enroll(
                            selectedAlgorithm, displayName: displayName, device: device, pin: submittedPIN, update: update
                        )]
                    }
                    return try await NativeSecurityKey.discover(device: device, pin: submittedPIN, update: update)
                }
            }
            do {
                residents = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                if enroll, let key = residents.first {
                    save(key)
                } else if residents.count == 1, let key = residents.first,
                          !manager.savedKeys.contains(where: { $0.publicKeyBlob == key.publicKey }) {
                    selected = key
                }
                if residents.isEmpty { error = String(localized: "No supported resident SSH keys found.") }
            } catch {
                let failure = error as? SecurityKeyFailure
                #if targetEnvironment(macCatalyst)
                if failure == .disconnected { self.device = nil }
                #endif
                if enroll && (failure == .cancelled || failure == .timeout || failure == .invalid || failure == .failed) {
                    self.error = error.localizedDescription + " " + String(localized: "If creation finished on the key, use Import before trying again.")
                } else if failure != .cancelled {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
#endif
