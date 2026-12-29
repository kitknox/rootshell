// Copyright (c) 2026 Kit Knox / Rootshell LLC

import SwiftUI
import UIKit

extension Ghostty.TerminalView {
    /// The multiplexer page over this terminal: one at most.
    var gatewayHost: UIViewController? { herdrGatewayHost ?? herdrCoreGatewayHost ?? rexGatewayHost }

    var gatewayKeyboardController: (any ServerGateway)? {
        if rexGatewayHost != nil { return RexController.controller(forGateway: uuid) }
        if herdrCoreGatewayHost != nil { return herdrCoreController }
        return nil
    }

    var gatewayDialogOwnsKeyboard: Bool {
        guard let controller = gatewayKeyboardController else { return false }
        return controller.isPresentingGatewayDialog || window?.rootViewController?.presentedViewController != nil
    }

    /// Keep the shell as first responder while its connection carries the gateway.
    func showGateway<Content: View>(_ content: Content) -> UIHostingController<Content> {
        #if targetEnvironment(macCatalyst)
        clearCursorRegistration()
        #endif
        rendererLayer?.isHidden = true
        let host = UIHostingController(rootView: content)
        UIView.performWithoutAnimation {
            // The terminal already reserves the docked keyboard and its toolbar.
            host.safeAreaRegions = .container
            host.view.backgroundColor = .clear
            var responder: UIResponder? = next
            while responder != nil, !(responder is UIViewController) { responder = responder?.next }
            let parent = responder as? UIViewController
            parent?.addChild(host)
            host.view.frame = gatewayFrame
            addSubview(host.view)
            host.didMove(toParent: parent)
        }
        return host
    }

    func removeGateway(_ host: UIViewController?) {
        host?.willMove(toParent: nil)
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        if !coversGatewayShell { rendererLayer?.isHidden = false }
    }

    /// Scrollback extends under the keyboard. Gateway controls must stay reachable.
    private var gatewayFrame: CGRect {
        bounds.divided(atDistance: bottomUnderlap, from: .maxYEdge).remainder
    }

    func layoutGatewayOverlay() {
        guard let view = rexGatewayHost?.viewIfLoaded ?? herdrCoreGatewayHost?.viewIfLoaded else { return }
        if view.frame != gatewayFrame { view.frame = gatewayFrame }
    }
}
