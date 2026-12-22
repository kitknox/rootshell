#if os(iOS) && (!targetEnvironment(macCatalyst) || STANDALONE)
import Combine
import SwiftUI
import UIKit

#if targetEnvironment(macCatalyst)
/// Each chooser owns one interaction. Both the touch and list paths return
/// the exact attachment the user chose, before any PIN is requested.
@MainActor @Observable final class USBKeyChooser {
    private(set) var choices: [NativeSecurityKey.Device] = []
    private var manual: AsyncStream<NativeSecurityKey.Device>.Continuation?

    func choose() async throws -> NativeSecurityKey.Device {
        let devices = try await SecurityKeyUSBConnection.devices()
        try Task.checkCancellation()
        let input = AsyncStream<NativeSecurityKey.Device>.makeStream(bufferingPolicy: .bufferingOldest(1))
        manual = input.continuation
        if devices.count > 1 { choices = devices }
        defer {
            manual?.finish()
            manual = nil
            choices = []
        }
        return try await SecurityKeyUSBConnection.choose(from: devices, manual: input.stream)
    }

    func select(_ device: NativeSecurityKey.Device) {
        manual?.yield(device)
    }
}

/// The key by name and serial, or by its port when it gives neither.
struct USBKeyLabel: View {
    let device: NativeSecurityKey.Device

    var body: some View {
        if let serial = device.details.serial {
            YubiKeyLabel(name: device.details.name, formFactor: device.details.formFactor, serial: serial)
        } else {
            Text(verbatim: device.label)
        }
    }
}

struct USBKeyPicker: View {
    let chooser: USBKeyChooser
    let cancel: () -> Void

    var body: some View {
        SecurityKeyCard {
            Image(systemName: "hand.tap").font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
            Text("Touch the security key you want to use").font(.headline).accessibilityAddTraits(.isHeader)
            Text("If your key doesn’t respond to touch, select it below.")
                .font(.subheadline).themedForeground(.secondary)
            ForEach(chooser.choices) { device in
                Button { chooser.select(device) } label: {
                    USBKeyLabel(device: device).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
        }
        .accessibilityAction(.escape, cancel)
    }
}
#endif

/// Present above the active sheet as well as the terminal. Keep one controller
/// through PIN entry, verification and user presence so there's no modal handoff.
@MainActor final class NativeSigningPrompt: ObservableObject {
    @Published private(set) var phase: NativeSecurityKey.Interaction?
    #if targetEnvironment(macCatalyst)
    let chooser = USBKeyChooser()
    private(set) var device: NativeSecurityKey.Device?
    #endif
    private weak var controller: UIViewController?
    private var continuation: CheckedContinuation<Data, Error>?
    private var worker: Task<Void, Never>?

    func sign(key: NativeSecurityKey, data: Data) async throws -> Data {
        try Task.checkCancellation()
        guard var presenter = WindowFocusRegistry.shared.securityKeyPromptWindow()?.rootViewController
        else { throw SecurityKeyFailure.cancelled }
        while let next = presenter.presentedViewController { presenter = next }
        guard !(presenter is UIAlertController), !presenter.isBeingDismissed,
              presenter.viewIfLoaded?.window != nil else { throw SecurityKeyFailure.busy }

        let name = SSHKeyManager.shared.savedKeys.first { $0.publicKeyBlob == key.publicKey }?.name
        let content = NativeSigningView(prompt: self, fingerprint: key.fingerprint, keyName: name) { [weak self] pin in
            self?.submit(pin, key: key, data: data)
        }
        let host = UIHostingController(rootView: content.tint(Color(uiColor: presenter.view.tintColor)))
        host.modalPresentationStyle = .overFullScreen
        host.overrideUserInterfaceStyle = presenter.traitCollection.userInterfaceStyle
        host.view.backgroundColor = .clear
        host.view.accessibilityViewIsModal = true
        controller = host

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                guard !Task.isCancelled else { cancel(); return }
                #if targetEnvironment(macCatalyst)
                phase = .working
                #endif
                presenter.present(host, animated: false)
                guard host.presentingViewController != nil else { finish(.failure(SecurityKeyFailure.busy)); return }
                #if targetEnvironment(macCatalyst)
                worker = Task { [self] in
                    do {
                        device = try await chooser.choose()
                        try Task.checkCancellation()
                        worker = nil
                        phase = nil
                    } catch {
                        finish(.failure(Task.isCancelled ? SecurityKeyFailure.cancelled : error))
                    }
                }
                #endif
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    private func submit(_ pin: String, key: NativeSecurityKey, data: Data) {
        guard continuation != nil, worker == nil else { return }
        #if targetEnvironment(macCatalyst)
        guard let device else { finish(.failure(SecurityKeyFailure.unavailable)); return }
        #else
        let device = NativeSecurityKey.Device()
        #endif
        phase = .working
        worker = Task { [self] in
            do {
                try Task.checkCancellation()
                let signature = try await key.sign(data, device: device, pin: pin) { [weak self] phase in
                    self?.phase = phase
                }
                try Task.checkCancellation()
                finish(.success(signature))
            } catch {
                finish(.failure(Task.isCancelled ? SecurityKeyFailure.cancelled : error))
            }
        }
    }

    func cancel() {
        // Let the worker drain the connection before releasing the operation.
        if let worker { worker.cancel() }
        else { finish(.failure(SecurityKeyFailure.cancelled)) }
    }

    private func finish(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        worker = nil
        controller?.dismiss(animated: false)
        continuation.resume(with: result)
    }
}

private struct NativeSigningView: View {
    @ObservedObject var prompt: NativeSigningPrompt
    let fingerprint: String
    let keyName: String?
    let submit: (String) -> Void

    private var details: SecurityKeyDetails {
        #if targetEnvironment(macCatalyst)
        prompt.device?.details ?? .init()
        #else
        .init()
        #endif
    }

    var body: some View {
        ZStack {
            if let phase = prompt.phase {
                #if targetEnvironment(macCatalyst)
                if !prompt.chooser.choices.isEmpty {
                    USBKeyPicker(chooser: prompt.chooser, cancel: prompt.cancel)
                } else {
                    SecurityKeyProgressOverlay(phase: phase, details: details, cancel: prompt.cancel)
                }
                #else
                SecurityKeyProgressOverlay(phase: phase, details: details, cancel: prompt.cancel)
                #endif
            } else {
                SecurityKeyCard {
                    #if targetEnvironment(macCatalyst)
                    if let device = prompt.device, device.details.serial == nil {
                        Text(verbatim: device.label).font(.subheadline)
                    }
                    #endif
                    SecurityKeyPINEntry(
                        purpose: .fido2(
                            fingerprint: fingerprint, keyName: keyName, details: details,
                            useBiometrics: { submit("") }
                        ),
                        onSubmit: submit,
                        onCancel: prompt.cancel
                    )
                }
            }
        }
        .onDisappear { prompt.cancel() }
    }
}

/// Shared by signing and Settings, including when the form action is offscreen.
struct SecurityKeyProgressOverlay: View {
    let phase: NativeSecurityKey.Interaction
    var details = SecurityKeyDetails()
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String {
        #if targetEnvironment(macCatalyst)
        switch phase {
        case .working: return String(localized: "Checking security key…")
        case .biometric: return String(localized: "Use the fingerprint sensor on your key")
        case .touch:
            guard let name = details.name else { return String(localized: "Touch your security key") }
            return String(localized: "Touch your \(name)", comment: "Hardware key overlay: waiting for physical touch")
        }
        #else
        return String(localized: "Hold your key near the top of your iPhone")
        #endif
    }

    var body: some View {
        SecurityKeyCard {
            #if targetEnvironment(macCatalyst)
            switch phase {
            case .working:
                ProgressView().controlSize(.large)
            case .touch:
                YubiKeyTouchIllustration(shape: details.formFactor.keyShape)
            case .biometric:
                Image(systemName: "touchid")
                    .font(.system(size: 48, weight: .medium))
                    .foregroundStyle(.tint)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                    .accessibilityHidden(true)
            }
            #else
            Image(systemName: "wave.3.right").font(.largeTitle).foregroundStyle(.tint)
                .accessibilityHidden(true)
            #endif
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Button("Cancel", role: .cancel, action: cancel)
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
        }
        .accessibilityAction(.escape, cancel)
        #if targetEnvironment(macCatalyst)
        .onChange(of: phase, initial: true) { _, newPhase in
            if newPhase != .working { AccessibilityNotification.Announcement(title).post() }
        }
        #endif
    }
}

private struct SecurityKeyCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.55).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16, content: content)
                        .multilineTextAlignment(.center)
                        .padding(24)
                        .frame(maxWidth: 360)
                        .overlayCardBackground()
                        .padding(20)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}
#endif
