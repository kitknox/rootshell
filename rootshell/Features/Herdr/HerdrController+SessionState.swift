// Copyright (c) 2026 Kit Knox / Rootshell LLC

import Foundation
import UIKit

extension HerdrController {
    /// The gateway stays covered until detaching returns it to its shell.
    var showsGatewayStatus: Bool { !didEnd }

    /// A connecting card would only flash on the way to the initial tab.
    /// A connect error reveals it so Retry is reachable.
    var holdsGatewayCardForInitialReveal: Bool {
        !didEnd && !hasProcessedInitialReveal && connectionError == nil
    }

    func publishSessionState() {
        publishManagementState()
        gateway?.updateHerdrGatewayOverlay()
        // A restored gateway is held off screen until its saved tab returns.
        // An error or an ended controller releases that hold.
        if didEnd || connectionError != nil { tabsModel.syncDisplayedTab() }
        NotificationCenter.default.post(name: .herdrControlStateDidChange, object: gatewayUUID)
    }

    /// Temporary visibility for an empty session must not consume the user's
    /// auto-hide preference, or change selection in an unrelated session.
    func revealEmptyGatewayIfNeeded() {
        guard let gatewayTabID, let tab = tabsModel.tab(withID: gatewayTabID), tab.isHiddenTmuxWindow else { return }
        rehideGatewayAfterEmpty = !didEnd && didAutoHideGateway
        tab.isHiddenTmuxWindow = false
    }

    func cancelNewTabRequests() {
        for task in newTabTasks.values { task.cancel() }
        newTabTasks.removeAll()
        emptySessionCreationID = nil
    }

    /// Empty-session errors live in the gateway view. A failed New Tab from
    /// a populated, selected session needs feedback without navigating away.
    func presentNewTabErrorIfNeeded() {
        guard let message = newTabError else { return }
        presentTabErrorIfNeeded(title: String(localized: "Couldn’t Create herdr Tab"), message: message)
    }

    func presentTabErrorIfNeeded(title: String, message: String) {
        guard !tabs.isEmpty,
              let window = frontTab?.focusedTerminal?.window
                ?? (tabsModel.selectedTabID == gatewayTabID ? gateway?.window : nil),
              window.isKeyWindow,
              let root = window.rootViewController else { return }
        var presenter = root
        while let presented = presenter.presentedViewController { presenter = presented }
        guard !(presenter is UIAlertController) else { return }
        let alert = UIAlertController(
            title: title,
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        presenter.present(alert, animated: true)
    }
}
