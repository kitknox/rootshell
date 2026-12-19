//
//  ReconnectionOverlayView.swift
//  rootshell
//
//  Overlay displayed on terminals that need reconnection after state restoration.
//

import SwiftUI

/// Overlay view for terminals pending reconnection
struct ReconnectionOverlayView: View {
    let state: Ghostty.TerminalView.RestorationState
    let connectionConfig: ConnectionConfig
    let onReconnect: () -> Void
    let onEnterPassword: (String) -> Void
    let onClose: () -> Void

    var body: some View {
        ReconnectPromptCard(
            title: stateTitle,
            subtitle: connectionConfig.displayName,
            icon: { stateIcon },
            content: { stateContent }
        )
    }

    @ViewBuilder
    private var stateIcon: some View {
        switch state {
        case .pendingReconnection:
            Image(systemName: "arrow.clockwise.circle")
                .font(.system(size: 48))
                .foregroundColor(.blue)
                .symbolEffect(.breathe, isActive: true)
        case .connectingFromRestore:
            ProgressView()
                .scaleEffect(1.5)
        case .needsPassword, .needsAuthentication:
            Image(systemName: "key.fill")
                .font(.system(size: 48))
                .foregroundColor(.orange)
                .symbolEffect(.wiggle, isActive: true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundColor(.red)
                .symbolEffect(.pulse, isActive: true)
        case .none:
            EmptyView()
        }
    }

    private var stateTitle: String {
        switch state {
        case .pendingReconnection:
            return String(localized: "Session Disconnected", comment: "Reconnection overlay: session lost")
        case .connectingFromRestore:
            return String(localized: "Reconnecting...", comment: "Reconnection overlay: in progress")
        case .needsPassword:
            return String(localized: "Password Required", comment: "Reconnection overlay: needs auth")
        case .needsAuthentication:
            return SSHConnectionFailure.authentication.title
        case .failed:
            return String(localized: "Reconnection Failed", comment: "Reconnection overlay: failed")
        case .none:
            return ""
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch state {
        case .pendingReconnection:
            HStack(spacing: 16) {
                Button(action: onReconnect) {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)

                Button(role: .destructive, action: onClose) {
                    Label("Close Tab", systemImage: "xmark")
                }
                .buttonStyle(.bordered)
            }

        case .connectingFromRestore:
            Text("Please wait...")
                .font(.caption)
                .foregroundColor(.secondary)

        case .needsPassword(let config):
            ReconnectPasswordSection(
                prompt: passwordPrompt(for: config),
                onSubmit: { password, _ in onEnterPassword(password) }
            )

        case .needsAuthentication:
            Button(action: onReconnect) {
                Label("Edit & Retry", systemImage: "pencil")
            }
            .buttonStyle(.borderedProminent)
            Button("Close Pane", role: .destructive, action: onClose)

        case .failed(let errorMessage):
            VStack(spacing: 16) {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)

                HStack(spacing: 16) {
                    Button(action: onReconnect) {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)

                    Button(role: .destructive, action: onClose) {
                        Label("Close Tab", systemImage: "xmark")
                    }
                    .buttonStyle(.bordered)
                }
            }

        case .none:
            EmptyView()
        }
    }

    private func passwordPrompt(for config: SSHConfig) -> String {
        // Check if it's jump host or target that needs password
        if let jump = config.jumpChain.first(where: { if case .password(let pwd) = $0.authMethod { return pwd.isEmpty }; return false }) {
            let userHost = "\(jump.username)@\(jump.host)"
            return String(localized: "Enter password for jump host \(userHost)", comment: "Password prompt for jump host reconnection")
        }
        let userHost = "\(config.username)@\(config.host)"
        return String(localized: "Enter password for \(userHost)", comment: "Password prompt for reconnection")
    }
}

// MARK: - Glass Background Modifier

extension View {
    @ViewBuilder
    func overlayCardBackground() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        #if os(visionOS)
        self.background(.regularMaterial, in: shape)
        #else
        if #available(iOS 26.0, macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .shadow(color: .black.opacity(0.2), radius: 12, x: 0, y: 6)
        }
        #endif
    }
}

#Preview("Pending Reconnection") {
    ReconnectionOverlayView(
        state: .pendingReconnection,
        connectionConfig: .ssh(SSHConfig(host: "example.com", username: "user", password: "")),
        onReconnect: {},
        onEnterPassword: { _ in },
        onClose: {}
    )
}

#Preview("Needs Password") {
    ReconnectionOverlayView(
        state: .needsPassword(SSHConfig(host: "example.com", username: "user", password: "")),
        connectionConfig: .ssh(SSHConfig(host: "example.com", username: "user", password: "")),
        onReconnect: {},
        onEnterPassword: { _ in },
        onClose: {}
    )
}

#Preview("Failed") {
    ReconnectionOverlayView(
        state: .failed("Connection timed out. The server may be unreachable."),
        connectionConfig: .ssh(SSHConfig(host: "example.com", username: "user", password: "")),
        onReconnect: {},
        onEnterPassword: { _ in },
        onClose: {}
    )
}

enum SSHRetryAction {
    case retry, edit
}

/// Initial SSH failures can be corrected without leaving the failed pane.
struct SSHFailureOverlay: View {
    let failure: SSHConnectionFailure
    let config: SSHConfig
    let onRetry: (SSHRetryAction) -> Void
    let onClose: () -> Void

    private var endpoint: String {
        let host = config.host.contains(":") ? "[\(config.host)]" : config.host
        return "\(config.username)@\(host):\(config.port)"
    }

    var body: some View {
        ReconnectPromptCard(title: failure.title, subtitle: endpoint) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
        } content: {
            VStack(spacing: 16) {
                Text(failure.guidance)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 300)
                HStack(spacing: 12) {
                    Button { onRetry(.retry) } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    Button { onRetry(.edit) } label: {
                        Label("Edit & Retry", systemImage: "pencil")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Close Pane", role: .destructive, action: onClose)
            }
        }
    }
}
