//
//  SettingsCloseItem.swift
//  rootshell
//
//  Close on pushed Settings screens on iPhone Duo, so leaving Settings
//  doesn't take one Back per level.
//

import SwiftUI

extension EnvironmentValues {
    /// Closes the phone sheet hosting these screens. Nil in the iPad panel and the Mac window.
    @Entry var closeSettings: DismissAction? = nil
}

extension View {
    /// Adds Close to a pushed Settings screen on iPhone Duo. Leave it off
    /// screens with their own Save or Cancel, where it would drop the edits.
    func settingsCloseItem() -> some View {
        #if !targetEnvironment(macCatalyst) && !os(visionOS)
        modifier(SettingsCloseItemModifier())
        #else
        self
        #endif
    }
}

#if !targetEnvironment(macCatalyst) && !os(visionOS)
private struct SettingsCloseItemModifier: ViewModifier {
    @Environment(\.closeSettings) private var closeSettings

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *), let closeSettings {
            content.modifier(DuoSettingsCloseItem(close: closeSettings))
        } else {
            content
        }
    }
}

@available(iOS 27.1, *)
private struct DuoSettingsCloseItem: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var verticalEdge
    @Environment(\.duoLayout) private var duoLayout
    let close: DismissAction

    func body(content: Content) -> some View {
        content.toolbar {
            if verticalEdge != nil {
                // Leading is the top of the rail: Close sits right under Back.
                ToolbarItem(placement: .topBarLeading) {
                    PanelBarButton.close("Done") { close() }
                }
                .visibilityPriority(.high)
            } else if duoLayout.hasHinge {
                // Pinned: outside the screen's own trailing actions.
                ToolbarItem(placement: .topBarPinnedTrailing) {
                    PanelBarButton.close("Done") { close() }
                }
            }
        }
    }
}
#endif
