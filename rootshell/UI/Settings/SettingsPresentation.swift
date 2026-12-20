//
//  SettingsPresentation.swift
//  rootshell
//
//  Settings sheet and sidebar presentation.
//

import SwiftUI

struct SettingsSplitView: View {
    var initialDestination: SettingsDestination? = nil
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) var dismiss
    @State private var navigationPath = NavigationPath()
    @State private var hasNavigatedToInitialDestination = false

    @State private var showDebugSettings = false
    @State private var searchReservedHeight: CGFloat = 88
    @State private var isSearchPresented = false
    @State private var searchText = ""

    private var showsRootSearch: Bool {
        navigationPath.isEmpty
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationStack(path: $navigationPath) {
                SettingsHomeList(showDebugSettings: $showDebugSettings)
                    .safeAreaInset(edge: .bottom) {
                        if showsRootSearch {
                            Color.clear.frame(height: searchReservedHeight)
                        }
                    }
                    .navigationTitle("Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            PanelBarButton.close("Done") {
                                if let onClose {
                                    onClose()
                                } else {
                                    dismiss()
                                }
                            }
                        }
                    }
                    .settingsNavigationDestinations(showDebugSettings: $showDebugSettings)
                    .onAppear {
                        handleInitialDestination()
                    }
            }

            if showsRootSearch {
                SettingsFloatingSearchChrome(
                    reservedHeight: $searchReservedHeight,
                    isPresented: $isSearchPresented,
                    searchText: $searchText,
                    onSelect: handleSearchSelection
                )
            }
        }
        .background {
            SettingsToggleShortcut {
                if let onClose { onClose() } else { dismiss() }
            }
        }
    }

    private func handleInitialDestination() {
        guard let initialDestination, !hasNavigatedToInitialDestination else { return }
        hasNavigatedToInitialDestination = true
        DispatchQueue.main.async {
            navigationPath.push(initialDestination)
        }
    }

    private func handleSearchSelection(_ entry: SettingsSearchEntry) {
        navigationPath.push(entry)
    }
}

/// Opening Settings resigns the terminal, restoring the menu's normal
/// modifiers. Keep the terminal's physical toggle available in Settings
/// without changing the shortcuts for text fields or other windows.
struct SettingsToggleShortcut: View {
    @ObservedObject private var menu = MenuShortcutState.shared
    @Setting(Settings.Keyboard.swapCommandOption) private var swap
    let close: () -> Void

    private var shortcut: KeyboardShortcut? {
        guard !menu.isRecordingCapture,
              let binding = KeybindManager.shared.activeBindings.first(where: { $0.action == .open_settings }),
              !binding.sequence.isSequence, let logical = binding.sequence.first else { return nil }
        let physical = swap ? CommandOptionSwap.trigger(logical) : logical
        if MenuShortcutState.menuRailOwnsShortcuts {
            // Duplicating a menu equivalent hides its shortcut glyph.
            guard physical != logical, !menu.swapsCommandOption else { return nil }
        }
        guard let key = physical.swiftUIKeyEquivalent else { return nil }
        return KeyboardShortcut(key, modifiers: physical.swiftUIEventModifiers)
    }

    var body: some View {
        if let shortcut {
            Button("", action: close)
                .keyboardShortcut(shortcut)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Open HTTP Capture

/// Closes Settings and opens the HTTP capture panel in the window that presented it.
/// Nil wherever Settings isn't presented over a terminal window, or capture isn't built.
struct OpenHTTPCaptureAction {
    let open: () -> Void

    func callAsFunction() {
        open()
    }
}

private struct OpenHTTPCaptureActionKey: EnvironmentKey {
    static let defaultValue: OpenHTTPCaptureAction? = nil
}

extension EnvironmentValues {
    var openHTTPCapture: OpenHTTPCaptureAction? {
        get { self[OpenHTTPCaptureActionKey.self] }
        set { self[OpenHTTPCaptureActionKey.self] = newValue }
    }
}

// MARK: - Settings Sheet Modifier

/// Presents settings differently based on device:
/// - iPhone: standard `.sheet()` with `SettingsView`
/// - visionOS: standard `.sheet()` with `SettingsSplitView`
/// - iPad: the shared deterministic `SidePanelOverlay` (trailing edge), the
///   same binding-driven overlay the tab and connection sidebars use — so
///   CMD-, toggles instantly and every dismiss animates identically.
/// - Mac: nothing here. Settings is its own window (`SettingsWindowController`),
///   and `showSettings` never turns on.
struct SettingsSheetModifier: ViewModifier {
    @Binding var showSettings: Bool
    var settingsDestination: SettingsDestination?
    var onDismiss: (() -> Void)?
    var openHTTPCapture: OpenHTTPCaptureAction?

    let themeColors: SheetThemeColors?
    let accentColor: Color?
    let colorScheme: ColorScheme?

    // Re-injected into the iPad overlay below: SidePanelOverlay hosts
    // its content in a window-level UIHostingController that inherits none of
    // MainView's environment, so settings views that read this object would
    // crash there. The sheet branches inherit it naturally.
    @EnvironmentObject private var ghosttyApp: Ghostty.App

    @Setting(Settings.Theme.themedUI) private var themedUIEnabled

    private var isPhone: Bool {
#if os(visionOS)
        return false
#else
        return UIDevice.current.userInterfaceIdiom == .phone
#endif
    }

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        if isPhone {
            content
                .sheet(isPresented: $showSettings, onDismiss: { onDismiss?() }) {
                    SettingsView(initialDestination: settingsDestination)
                        .environment(\.openHTTPCapture, openHTTPCapture)
                        .sheetPalette(themeColors, accentColor: accentColor)
                        // Keep the theme local to Settings. A light presentation
                        // override flashes above the tabs as iOS scales down
                        // the presenting view in a dark window.
                        .transformEnvironment(\.colorScheme) { scheme in
                            if let colorScheme { scheme = colorScheme }
                        }
                }
        } else {
        #if os(visionOS)
            content
                .sheet(isPresented: $showSettings, onDismiss: { onDismiss?() }) {
                    SettingsSplitView(initialDestination: settingsDestination, onClose: { showSettings = false })
                        .environment(\.openHTTPCapture, openHTTPCapture)
                        .themedSheet(themeColors: themeColors, accentColor: accentColor, colorScheme: colorScheme)
                }
        #else
            // iPad: the SAME deterministic, binding-driven overlay the
            // tab and connection sidebars use. Flipping `showSettings` animates
            // the slide-out directly (no deferred flip, no gate), so rapid
            // back-to-back CMD-, presses toggle reliably and every dismiss —
            // keyboard, Escape, Done, backdrop — looks identical.
            content
                .overlay {
                    SidePanelOverlay(
                        isPresented: $showSettings,
                        edge: .trailing,
                        panelWidth: 420,
                        backdropAlpha: themeColors != nil ? 0.4 : 0.5,
                        resignFirstResponderOnDismiss: true,
                        escapeDismisses: true,
                        content: {
                            SettingsSidebarPanelView(
                                settingsDestination: settingsDestination,
                                themeColors: themeColors,
                                accentColor: accentColor,
                                colorScheme: colorScheme,
                                onClose: { showSettings = false }
                            )
                            .environmentObject(ghosttyApp)
                            .environment(\.openHTTPCapture, openHTTPCapture)
                        }
                    )
                    .ignoresSafeArea()
                    .ignoresSafeArea(.keyboard)
                }
                .onChange(of: showSettings) { _, newValue in
                    // The overlay has no onDismiss callback; mirror the sheet
                    // paths by clearing the requested destination on close.
                    if !newValue { onDismiss?() }
                }
        #endif
        }
        #endif
    }
}

// MARK: - Settings Sidebar Panel

#if !targetEnvironment(macCatalyst) && !os(visionOS)
/// Panel content hosted inside the shared `SidePanelOverlay` (iPad).
/// The overlay owns the backdrop and the slide transform; this view only
/// supplies the panel chrome (rounded background, shadow, theming) plus the
/// Escape catcher — mirroring `ConnectionSidebarPanelView`.
private struct SettingsSidebarPanelView: View {
    let settingsDestination: SettingsDestination?
    let themeColors: SheetThemeColors?
    let accentColor: Color?
    let colorScheme: ColorScheme?
    let onClose: () -> Void

    private let sidebarMaxWidth: CGFloat = 420
    private let sidebarCornerRadius: CGFloat = 20
    private let sidebarVerticalContentPadding: CGFloat = 6

    private var sheetBackground: Color {
        themeColors?.background ?? Color(uiColor: .systemBackground)
    }

    /// Left edge rounded (the trailing/right panel's mirror of the connection
    /// sidebar); the right edge is flush against the screen.
    private var panelShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: sidebarCornerRadius,
            bottomLeadingRadius: sidebarCornerRadius,
            bottomTrailingRadius: 0,
            topTrailingRadius: 0,
            style: .continuous
        )
    }

    var body: some View {
        ZStack {
            panelShape.fill(sheetBackground)

            SettingsSplitView(initialDestination: settingsDestination, onClose: onClose)
                .environment(\.sheetThemeColors, themeColors)
                .padding(.vertical, sidebarVerticalContentPadding)

            // Escape closes from inside the panel (the terminal is no longer
            // first responder behind the overlay).
            Button("") {
                onClose()
            }
            .keyboardShortcut(.escape, modifiers: [])
            .opacity(0)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: sidebarMaxWidth)
        .frame(maxHeight: .infinity)
        // Set the scheme via the ENVIRONMENT, not `preferredColorScheme`: this
        // is an in-window overlay (like the connection/tab panels), and
        // `preferredColorScheme` would propagate up and darken the whole
        // window. The old fullScreenCover could use it because a cover is its
        // own presentation context.
        .optionalColorSchemeEnvironment(colorScheme)
        .clipShape(panelShape)
        .shadow(color: .black.opacity(0.3), radius: 20, x: -5)
        .tint(accentColor)
        .ignoresSafeArea(.keyboard)
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
    }
}
#endif
