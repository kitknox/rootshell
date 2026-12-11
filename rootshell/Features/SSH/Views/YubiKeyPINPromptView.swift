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

#Preview {
    YubiKeyPINPromptView(
        request: YubiKeyPINRequest(
            keyName: "Authentication (9a)",
            attemptsRemaining: 3
        ) { _ in },
        onSubmit: { _ in },
        onCancel: {}
    )
}
