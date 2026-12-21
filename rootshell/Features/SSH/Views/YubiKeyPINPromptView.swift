//
//  YubiKeyPINPromptView.swift
//  rootshell
//
//  PIN entry prompt for YubiKey operations
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// Modal view for entering YubiKey PIN
struct YubiKeyPINPromptView: View {
    let request: YubiKeyPINRequest
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        ScrollView {
            SecurityKeyPINEntry(
                purpose: .piv(slot: request.keyName, attemptsRemaining: request.attemptsRemaining),
                signingRoles: request.signingRoles,
                onSubmit: onSubmit,
                onCancel: onCancel
            )
            .padding(24)
            .frame(idealWidth: 360, maxWidth: 360)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        #if !os(visionOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .background { sheetThemeColors?.background.ignoresSafeArea() }
        .presentationSizing(.fitted)
        .interactiveDismissDisabled()
    }
}

/// Management and GPG export can already be inside a modal, above MainView.
/// Read the hosting scene locally because side panels use a separate SwiftUI root.
struct YubiKeyPINSubSheet: ViewModifier {
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var subSheetID = UUID()
    @State private var isPresented = false
    private let manager = YubiKeyConnectionManager.shared

    func body(content: Content) -> some View {
        let request = manager.pendingPINRequest(forSubSheet: subSheetID)
        content
            .background(SceneReader(id: subSheetID))
            .onChange(of: request) { _, request in isPresented = request != nil }
            .sheet(isPresented: $isPresented) {
                if let request {
                    YubiKeyPINPromptView(request: request) { pin in
                        manager.completePINRequest(id: request.id, with: pin)
                    } onCancel: {
                        manager.completePINRequest(id: request.id, with: nil)
                    }
                    .id(request.id)
                    .themedSubSheet(sheetThemeColors)
                }
            }
    }

    private struct SceneReader: UIViewRepresentable {
        let id: UUID

        func makeUIView(context: Context) -> ReaderView {
            let view = ReaderView()
            view.isUserInteractionEnabled = false
            view.presenterID = id
            return view
        }

        func updateUIView(_ uiView: ReaderView, context: Context) {}

        static func dismantleUIView(_ view: ReaderView, coordinator: ()) {
            guard let id = view.presenterID else { return }
            view.presenterID = nil
            let manager = YubiKeyConnectionManager.shared
            manager.registerPINSubSheet(id, in: nil)
            if let request = manager.pendingPINRequest(forSubSheet: id) {
                Task { @MainActor in manager.completePINRequest(id: request.id, with: nil) }
            }
        }

        final class ReaderView: UIView {
            var presenterID: UUID?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                guard let presenterID else { return }
                YubiKeyConnectionManager.shared.registerPINSubSheet(
                    presenterID, in: window?.windowScene?.session.persistentIdentifier)
            }
        }
    }
}

#Preview {
    YubiKeyPINPromptView(
        request: YubiKeyPINRequest(
            sceneSessionID: "preview",
            keyName: "Authentication (9a)",
            attemptsRemaining: 3
        ) { _ in },
        onSubmit: { _ in },
        onCancel: {}
    )
}
