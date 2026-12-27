//
//  HerdrCoreTabMenu.swift
//  rootshell
//
//  Context menu items that start a terminal on a herdr-core connection.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// herdr-core section of a tab context menu. Renders nothing for other tabs.
struct HerdrCoreTabMenuItems: View {
    let tab: TabModel

    private var controller: HerdrCoreController? {
        TabsModel.herdrCoreOwnerID(for: tab).flatMap(HerdrCoreController.controller(forGateway:))
    }

    var body: some View {
        if let controller {
            HerdrCoreNewTerminalButton(controller: controller, source: tab.herdrCoreAddress)
        }
    }
}

/// Starts a terminal in the space of `source`, or outside every space.
struct HerdrCoreNewTerminalButton: View {
    let controller: HerdrCoreController
    let source: String?

    var body: some View {
        Button("New herdr-core Terminal", systemImage: "plus.rectangle.on.rectangle") {
            controller.newTerminal(near: source)
        }
        .disabled(!controller.isActive)
    }
}
