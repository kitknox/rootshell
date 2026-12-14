import UIKit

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
