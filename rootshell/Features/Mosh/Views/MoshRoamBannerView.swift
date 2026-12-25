//
//  MoshRoamBannerView.swift
//  rootshell
//
//  SwiftUI view for Mosh roam banner overlay with liquid glass effect
//

import SwiftUI

/// Modern pill-shaped Mosh roam banner overlay
///
/// Features:
/// - Rounded rectangle that adapts to content size
/// - Liquid glass effect on iOS 26+ / macOS 26+
/// - System colors that adapt to light/dark mode
/// - "R" badge to indicate roaming state
/// - Hole-punch activity indicator
/// - Graceful text wrapping for long messages
struct MoshRoamBannerView: View {
    struct Action {
        let title: LocalizedStringKey
        let perform: () -> Void

        static func rebuildJumpConnection(_ perform: @escaping () -> Void) -> Action {
            Action(title: "Rebuild Jump Connection", perform: perform)
        }

        static func reconnect(_ perform: @escaping () -> Void) -> Action {
            Action(title: "Reconnect", perform: perform)
        }
    }

    let state: MoshRoamBannerState
    var action: Action? = nil

    /// Maximum width for the banner (leaves margin on sides)
    private let maxWidth: CGFloat = 400

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            // Stays at top when text wraps
            indicator

            // Message and hole-punch indicator in a flexible layout
            VStack(alignment: .leading, spacing: 4) {
                // Message text - allows wrapping
                Text(state.message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let action {
                    Button(action.title, action: action.perform)
                        .font(.system(size: 12))
                }

                // Hole-punch indicator on its own line if present
                if state.holePunchInProgress {
                    HStack(spacing: 4) {
                        Image(systemName: "network.badge.shield.half.filled")
                            .symbolEffect(.pulse, isActive: true)
                            .scaleEffect(0.6)
                            #if os(visionOS)
                            .foregroundStyle(.primary)
                            #else
                            .foregroundStyle(.secondary)
                            #endif

                        Text("Punching...")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: maxWidth)
        .bannerBackground()
    }

    @ViewBuilder
    private var indicator: some View {
        switch state.indicator {
        case .roamBadge:
            Text("R")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.secondary.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 4))
        case .progress:
            ProgressView()
                .controlSize(.mini)
                .accessibilityHidden(true)
        case .warning, .offline:
            Image(systemName: state.indicator == .offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Banner Background Extension

extension View {
    /// Applies appropriate background based on platform and OS version
    ///
    /// - iOS 26+/macOS 26+: Uses liquid glass effect via `.glassEffect()`
    /// - Earlier versions: Uses `.ultraThinMaterial` as fallback
    /// - visionOS: Uses `.regularMaterial` for proper volumetric appearance
    @ViewBuilder
    func bannerBackground() -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        #if os(visionOS)
        self
            .background(.regularMaterial, in: shape)
        #else
        if #available(iOS 26.0, macOS 26.0, *) {
            self
                .glassEffect(.regular, in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
        }
        #endif
    }
}
