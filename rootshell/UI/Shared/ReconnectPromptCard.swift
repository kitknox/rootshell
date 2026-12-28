//
//  ReconnectPromptCard.swift
//  rootshell
//
//  Reusable card chrome + password-entry section shared by the terminal
//  reconnection overlay (and future pane types that restore sessions).
//

import SwiftUI

/// Dimmed backdrop with a card centered in the space above the keyboard: icon
/// slot, title, subtitle, and a caller-supplied content slot underneath.
struct ReconnectPromptCard<Icon: View, Content: View>: View {
    let title: String
    let subtitle: String
    /// How much of the bottom the keyboard and its toolbar cover.
    var bottomClearance: CGFloat = 0
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let content: () -> Content

    @Environment(\.sheetThemeColors) private var theme

    /// Opaque: over glass the text's contrast depended on the terminal behind.
    private var fill: Color { theme?.background ?? Color(.secondarySystemBackground) }

    var body: some View {
        GeometryReader { geometry in
            let available = max(0, geometry.size.height - bottomClearance)
            ZStack(alignment: .top) {
                Color.black.opacity(0.6)
                    .ignoresSafeArea()

                ScrollView {
                    card(showsIcon: available >= 320)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: available)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: available)
            }
        }
    }

    private func card(showsIcon: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(spacing: 16) {
            if showsIcon { icon() }

            VStack(spacing: 4) {
                Text(title)
                    .font(.headline)
                    .themedForeground(.primary)

                Text(subtitle)
                    .font(.subheadline)
                    .themedDetail()
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .multilineTextAlignment(.center)

            content()
        }
        .padding(20)
        .frame(maxWidth: 360)
        .background(fill, in: shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.15)) }
        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
    }
}

/// Password prompt section for the card's content slot: optional
/// explanatory prompt, focused secure field, optional "Save Password" toggle,
/// and Close / Connect buttons. Owns the typed password locally and hands it
/// (plus the toggle value, always true when the toggle is hidden) to `onSubmit`.
struct ReconnectPasswordSection: View {
    var prompt: String?
    var showsSaveToggle: Bool = false
    let onSubmit: (String, Bool) -> Void
    let onClose: () -> Void

    @State private var password: String = ""
    @State private var savePassword = true
    @FocusState private var passwordFieldFocused: Bool
    @Environment(\.sheetThemeColors) private var theme
    @Environment(\.themeLabels) private var labels

    var body: some View {
        VStack(spacing: 16) {
            if let prompt {
                Text(prompt)
                    .font(.subheadline)
                    .themedForeground(.primary)
                    .multilineTextAlignment(.center)
            }

            passwordField

            if showsSaveToggle {
                Toggle("Save Password", isOn: $savePassword)
            }

            HStack(spacing: 12) {
                Button(role: .cancel, action: onClose) {
                    Text("Close Pane").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(action: submit) {
                    Text("Connect").frame(maxWidth: .infinity)
                }
                .buttonStyle(.readableProminent)
                .disabled(password.isEmpty)
            }
            .controlSize(.large)
        }
        .onAppear {
            passwordFieldFocused = true
        }
    }

    private var passwordField: some View {
        let fill = theme?.rowBackground ?? Color(.tertiarySystemBackground)
        let ink = labels?.adding(fill)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return SecureField("Password", text: $password,
                           prompt: Text("Password").foregroundStyle(ink?.secondary ?? Color(.secondaryLabel)))
            .textFieldStyle(.plain)
            .textContentType(.password)
            .submitLabel(.go)
            .foregroundStyle(ink?.primary ?? .primary)
            .focused($passwordFieldFocused)
            .onSubmit(submit)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(passwordFieldFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.25)))
            }
            .contentShape(shape)
            .onTapGesture { passwordFieldFocused = true }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        onSubmit(password, savePassword)
    }
}
