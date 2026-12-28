import SwiftUI
import UIKit

/// Equatable owner for `.contextMenu`, so neither live label updates nor parent
/// renders rebuild the menu. `content` still observes in its own scope.
struct TabContextMenuRow<Identity: Equatable, RowContent: View, MenuContent: View>: View, Equatable {
    let identity: Identity
    let content: RowContent
    let menu: () -> MenuContent

    init(
        identity: Identity,
        @ViewBuilder content: () -> RowContent,
        @ViewBuilder menu: @escaping () -> MenuContent
    ) {
        self.identity = identity
        self.content = content()
        self.menu = menu
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity
    }

    var body: some View {
        content.contextMenuWithIcons {
            TabContextMenuContents(build: menu)
        }
        .tint(nil)
    }
}

/// Non-equatable and lazily built, so each presentation reads current state.
private struct TabContextMenuContents<Content: View>: View {
    @ViewBuilder let build: () -> Content

    var body: some View {
        build()
    }
}

/// Style only the items. The button opening the menu may need an icon-only
/// label, especially in a toolbar.
struct MenuWithIcons<Content: View, Label: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let label: Label

    var body: some View {
        Menu {
            content.showMenuItemIcons()
        } label: {
            label
        }
    }
}

extension View {
    func contextMenuWithIcons<Items: View>(@ViewBuilder menuItems: () -> Items) -> some View {
        // UIKit presents the menu in the window's appearance, which may
        // differ from the terminal palette. Let the menu resolve its own
        // label and destructive colors instead of inheriting the pane tint.
        contextMenu {
            menuItems().showMenuItemIcons().tint(nil)
        }
    }

    /// SwiftUI hides SF Symbols in most Mac menus starting with Catalyst 27.
    @ViewBuilder
    func showMenuItemIcons() -> some View {
        #if targetEnvironment(macCatalyst)
        if #available(macCatalyst 27.0, *) {
            labelStyle(.titleAndIcon)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

extension UIMenu {
    @MainActor
    static func contextMenuWithImages(children: [UIMenuElement]) -> UIMenu {
        showContextMenuImages(in: children)
        return UIMenu(children: children)
    }

    /// Catalyst 27 hides context menu symbols by default, including those in inline groups.
    /// Deferred menus must apply this when their elements become available.
    @MainActor
    static func showContextMenuImages(in elements: [UIMenuElement]) {
        #if targetEnvironment(macCatalyst) && compiler(>=6.4)
        if #available(macCatalyst 27.0, *) {
            for element in elements {
                if element.image != nil {
                    element.preferredImageVisibility = .visible
                }
                if let submenu = element as? UIMenu {
                    showContextMenuImages(in: submenu.children)
                }
            }
        }
        #endif
    }
}
