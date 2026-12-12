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
                .onChange(of: presentation.presentedBrowser, initial: true) { old, new in
                    old?.setPresenterControls(false)
                    new?.setPresenterControls(true)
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
/// presents there. Keyboard, toolbar and zoom affect the local viewport.
/// Applied in both modes so the tabs' view identity never changes.
struct ExternalDisplayStageModifier: ViewModifier {
    let presentation: ExternalDisplayPresentation
    let bottomInset: CGFloat
    let bottomSafeArea: CGFloat
    let showsControls: Bool
    let tabletopUnderlap: CGFloat
    @Environment(\.terminalTopSafeEdge) private var topSafeEdge
    @Environment(\.floatingPaneTheme) private var windowTheme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let container = proxy.size
            let stage = presentation.stageSize
            let browser = presentation.presentedBrowser
            let top: CGFloat = stage == nil ? 0 : topSafeEdge
            let bottom = stage == nil ? 0 : max(bottomSafeArea, bottomInset)
            let height = max(1, container.height - top - bottom)
            let regions = ExternalPreviewRegions(
                space: CGSize(width: container.width, height: height), stage: stage ?? container,
                browser: browser != nil, addressHeight: BrowserPaneView.barHeight,
                browserInRail: browser?.model.controlsInRail == true)
            let available = regions.viewport
            let state = browser?.model.externalPreview ?? presentation.tabPreview
            let terminal = stage == nil ? nil : presentation.focusedTerminal
            // Fit the desktop initially. Enlarge a terminal from the prompt side.
            let zoom = browser == nil ? (state?.zoom ?? 1) : state?.zoom
            let anchor = terminal == nil ? CGPoint(x: 0.5, y: 0.5) : CGPoint(x: 0, y: 1)
            let preview = stage.map {
                ExternalPreviewLayout(stage: $0, available: available,
                                      zoom: browser?.model.overlay == nil ? zoom : 1,
                                      center: state?.center ?? anchor)
            }
            let clip = BottomExtendedRect(bottom: stage == nil ? tabletopUnderlap : 0)
            ZStack(alignment: .topLeading) {
                content
                    // The stage sits below the window's safe areas; its rows start at the top.
                    .transformEnvironment(\.terminalTopSafeEdge) { if stage != nil { $0 = 0 } }
                    .frame(width: stage?.width, height: stage?.height)
                    .scaleEffect(preview?.scale ?? 1, anchor: .topLeading)
                    .offset(x: preview?.origin.x ?? 0, y: preview?.origin.y ?? 0)
                    .frame(width: stage == nil ? nil : available.width,
                           height: stage == nil ? nil : available.height, alignment: .topLeading)
                    // Clip swiping tabs and phone zoom to the local viewport.
                    .clipShape(clip)
                    // A visual clip alone leaves the transformed web view able
                    // to intercept taps on the tab strip and presenter controls.
                    .contentShape(.interaction, clip)
                    .offset(y: top)
                if let preview, let stage, let state, showsControls {
                    // The device controls sit on the window surface, regardless of page or remote appearance.
                    let scheme = windowTheme.theme.terminalSurfaceScheme ?? colorScheme
                    if let browser {
                        BrowserPresenterControls(presentation: presentation, pane: browser, layout: preview,
                                                 stage: stage, regions: regions)
                            .environment(\.colorScheme, scheme)
                            .browserThemed(browser)
                            .id(browser.uuid)
                            .frame(width: available.width, height: height)
                            .offset(y: top)
                    } else if regions.controls.height > 0 {
                        ExternalPreviewControls(presentation: presentation, state: state, layout: preview,
                                                stage: stage, terminal: terminal)
                            .environment(\.colorScheme, scheme)
                            .frame(width: regions.controls.width, height: regions.controls.height)
                            .offset(x: regions.controls.minX, y: top + regions.controls.minY)
                    }
                }
            }
        }
    }
}

struct ExternalFontControls: View {
    let terminal: Ghostty.TerminalView

    var body: some View {
        HStack(spacing: 0) {
            fontButton(.decreaseFontSize, terminal: terminal, systemImage: "textformat.size.smaller",
                       label: String(localized: "Decrease Font Size", comment: "External display bar button"))
            fontButton(.increaseFontSize, terminal: terminal, systemImage: "textformat.size.larger",
                       label: String(localized: "Increase Font Size", comment: "External display bar button"))
        }
    }

    /// The same font size change as ⌘+ / ⌘− and pinch, on the focused pane.
    /// Posted from the pane so only this window takes it.
    private func fontButton(_ name: Notification.Name, terminal: Ghostty.TerminalView,
                            systemImage: String, label: String) -> some View {
        Button {
            NotificationCenter.default.post(name: name, object: terminal)
        } label: {
            Image(systemName: systemImage)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }
}
