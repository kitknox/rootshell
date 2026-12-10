//
//  ExternalDisplayStage.swift
//  rootshell
//
//  Device side of presenter mode: registers the window's external display
//  accessory, and lays the terminal tabs out at the display's size, scaled to
//  fit above the keyboard with a control bar beneath.
//

import SwiftUI

/// Registers the window's accessory (iOS 27+) and feeds the presentation its
/// window. A pass-through where scene accessories don't exist.
struct ExternalDisplayAccessoryModifier: ViewModifier {
    let presentation: ExternalDisplayPresentation
    let tabsModel: TabsModel
    let windowId: String

    #if !targetEnvironment(macCatalyst) && !os(visionOS)
    @Setting(Settings.Window.externalDisplayEnabled) private var enabled

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content
                .onChange(of: windowId, initial: true) { _, id in
                    presentation.attach(windowId: id, tabsModel: tabsModel)
                }
                .sceneAccessory {
                    ExternalNonInteractiveAccessory(isEnabled: $enabled) {
                        ExternalDisplayScreen(presentation: presentation, tabsModel: tabsModel)
                            .ignoresSafeArea()
                            .onAppear { presentation.setShown(true) }
                            .onDisappear { presentation.setShown(false) }
                    }
                }
        } else {
            content
        }
    }
    #else
    func body(content: Content) -> some View { content }
    #endif
}

/// Lays the terminal tabs out at the external display's size while the window
/// presents there, scaled to fit between the window's top safe edge and
/// `bottomInset`. Top-aligned, so the keyboard coming and going only rescales
/// it. Applied in both modes so the tabs' view identity never changes.
struct ExternalDisplayStageModifier: ViewModifier {
    let presentation: ExternalDisplayPresentation
    let bottomInset: CGFloat
    @Environment(\.terminalTopSafeEdge) private var topSafeEdge

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let container = proxy.size
            let stage = presentation.stageSize
            let barHeight: CGFloat = stage == nil ? 0 : ExternalDisplayStageBar.height
            let top: CGFloat = stage == nil ? 0 : topSafeEdge
            let available = CGSize(
                width: container.width,
                height: max(1, container.height - top - bottomInset - barHeight))
            let scale = stage.map { min(available.width / $0.width, available.height / $0.height) } ?? 1
            let fitted = stage.map { CGSize(width: $0.width * scale, height: $0.height * scale) } ?? container
            let origin = CGPoint(
                x: stage == nil ? 0 : (container.width - fitted.width) / 2,
                y: top)
            ZStack(alignment: .topLeading) {
                content
                    // The stage sits below the window's safe areas; its rows start at the top.
                    .transformEnvironment(\.terminalTopSafeEdge) { if stage != nil { $0 = 0 } }
                    .frame(width: stage?.width, height: stage?.height)
                    .scaleEffect(scale, anchor: .topLeading)
                    .offset(x: origin.x, y: origin.y)
                if stage != nil {
                    // The display's edges, where the theme background would hide them.
                    Rectangle()
                        .strokeBorder(.secondary.opacity(0.5), lineWidth: 1)
                        .frame(width: fitted.width, height: fitted.height)
                        .offset(x: origin.x, y: origin.y)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    ExternalDisplayStageBar(presentation: presentation)
                        .frame(width: fitted.width, height: barHeight)
                        .offset(x: origin.x, y: origin.y + fitted.height)
                }
            }
        }
    }
}

/// Under the scaled stage: what is happening, and font size for terminal panes.
struct ExternalDisplayStageBar: View {
    static let height: CGFloat = 40

    let presentation: ExternalDisplayPresentation

    var body: some View {
        HStack(spacing: 4) {
            Label("External Display", systemImage: "tv")
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
            Spacer(minLength: 4)
            // A page tab or a focused remote screen has no font to change.
            if let terminal = presentation.focusedTerminal {
                fontButton(.decreaseFontSize, terminal: terminal, systemImage: "textformat.size.smaller",
                           label: String(localized: "Decrease Font Size", comment: "External display bar button"))
                fontButton(.increaseFontSize, terminal: terminal, systemImage: "textformat.size.larger",
                           label: String(localized: "Increase Font Size", comment: "External display bar button"))
                    .padding(.trailing, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .padding(.top, 4)
        .lineLimit(1)
    }

    /// The same font size change as ⌘+ / ⌘− and pinch, on the focused pane.
    /// Posted from the pane so only this window takes it.
    private func fontButton(_ name: Notification.Name, terminal: Ghostty.TerminalView,
                            systemImage: String, label: String) -> some View {
        Button {
            NotificationCenter.default.post(name: name, object: terminal)
        } label: {
            Image(systemName: systemImage)
                .frame(width: 44, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }
}
