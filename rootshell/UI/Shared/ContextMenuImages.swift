import SwiftUI
import UIKit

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
        contextMenu {
            menuItems().showMenuItemIcons()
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
