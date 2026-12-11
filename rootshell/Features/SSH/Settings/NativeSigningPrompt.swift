#if os(iOS) && (!targetEnvironment(macCatalyst) || STANDALONE)
import Combine
import SwiftUI
import UIKit

/// Present above the active sheet as well as the terminal. Keep one controller
/// through PIN entry, verification and user presence so there's no modal handoff.
@MainActor final class NativeSigningPrompt: ObservableObject {
    @Published private(set) var phase: NativeSecurityKey.Interaction?
    private weak var controller: UIViewController?
    private var continuation: CheckedContinuation<Data, Error>?
    private var worker: Task<Void, Never>?

    func sign(key: NativeSecurityKey, data: Data) async throws -> Data {
        try Task.checkCancellation()
        guard var presenter = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil })?.keyWindow?.rootViewController
        else { throw SecurityKeyFailure.cancelled }
        while let next = presenter.presentedViewController { presenter = next }
        guard !(presenter is UIAlertController), !presenter.isBeingDismissed,
              presenter.viewIfLoaded?.window != nil else { throw SecurityKeyFailure.busy }

        let content = NativeSigningView(prompt: self, fingerprint: key.fingerprint) { [weak self] pin in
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
                presenter.present(host, animated: false)
                if host.presentingViewController == nil { finish(.failure(SecurityKeyFailure.busy)) }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    private func submit(_ pin: String, key: NativeSecurityKey, data: Data) {
        guard continuation != nil, worker == nil else { return }
        phase = .working
        worker = Task { [self] in
            do {
                try Task.checkCancellation()
                let signature = try await key.sign(data, pin: pin) { [weak self] phase in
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
    let submit: (String) -> Void

    var body: some View {
        ZStack {
            if let phase = prompt.phase {
                SecurityKeyProgressOverlay(phase: phase, cancel: prompt.cancel)
            } else {
                SecurityKeyCard {
                    SecurityKeyPINEntry(
                        purpose: .fido2(fingerprint: fingerprint, useBiometrics: { submit("") }),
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
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String {
        #if targetEnvironment(macCatalyst)
        switch phase {
        case .working: return String(localized: "Checking security key…")
        case .biometric: return String(localized: "Use the fingerprint sensor on your key")
        case .touch: return String(localized: "Touch your security key")
        }
        #else
        return String(localized: "Hold your key near the top of your iPhone")
        #endif
    }

    var body: some View {
        SecurityKeyCard {
            #if targetEnvironment(macCatalyst)
            if phase == .working {
                ProgressView().controlSize(.large)
            } else {
                Image(systemName: phase == .biometric ? "touchid" : "hand.tap.fill")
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
