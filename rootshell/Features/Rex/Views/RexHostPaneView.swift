//
//  RexHostPaneView.swift
//  rootshell
//
//  The pane a Rex connection hangs off when no terminal carries it: it shows
//  the connection's state and the server's sessions. Its tab is hidden while
//  the connection has window tabs to show.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UIKit

final class RexHostPaneView: SplitPaneView {
    let endpoint: RexEndpoint
    private(set) weak var controller: RexController?
    private var host: UIHostingController<RexHostView>?
    /// Closes this pane's tab, which ends the connection.
    var onDisconnect: (() -> Void)?

    init(endpoint: RexEndpoint, uuid: UUID = UUID()) {
        self.endpoint = endpoint
        super.init(uuid: uuid, frame: .zero)
        // The hosted view draws the themed background.
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func bind(_ controller: RexController) {
        self.controller = controller
        installHostIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        installHostIfNeeded()
    }

    private func installHostIfNeeded() {
        guard host == nil, window != nil, let controller else { return }
        let content = RexHostView(controller: controller, disconnect: { [weak self] in self?.onDisconnect?() })
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        var responder: UIResponder? = next
        while responder != nil, !(responder is UIViewController) { responder = responder?.next }
        let parent = responder as? UIViewController
        parent?.addChild(host)
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        host.didMove(toParent: parent)
        self.host = host
    }

    override func prepareForClose() {
        controller?.stop()
        host?.willMove(toParent: nil)
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        host = nil
    }
}
