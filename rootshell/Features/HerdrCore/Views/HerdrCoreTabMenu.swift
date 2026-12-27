//
//  HerdrCoreTabMenu.swift
//  rootshell
//
//  Context menu items that start or kill a terminal on a herdr-core
//  connection, and the confirmation shown before a kill.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

/// Dialog state for the herdr-core menu items; one per host view as `@State`.
@MainActor @Observable
final class HerdrCoreTabDialogCoordinator {
    /// The terminal and the core it belonged to when Kill was chosen.
    struct KillRequest {
        let controller: HerdrCoreController
        let address: String
        let title: String
        let core: String?
    }

    var killRequest: KillRequest?

    func requestKill(_ terminal: HerdrCore.Terminal, controller: HerdrCoreController) {
        killRequest = .init(controller: controller, address: terminal.address,
                            title: controller.title(of: terminal), core: controller.coreID)
    }
}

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

/// "Kill…" for the terminal of an open tab, placed by each host next to Close.
/// Renders nothing for other tabs.
struct HerdrCoreKillMenuItem: View {
    let tab: TabModel
    let dialogs: HerdrCoreTabDialogCoordinator

    var body: some View {
        if let controller = HerdrCoreController.controller(forTab: tab),
           let address = tab.herdrCoreAddress, let terminal = controller.terminal(address) {
            HerdrCoreKillButton(controller: controller, terminal: terminal, dialogs: dialogs)
        }
    }
}

/// Asks to confirm killing a terminal. Renders nothing once it has finished.
struct HerdrCoreKillButton: View {
    let controller: HerdrCoreController
    let terminal: HerdrCore.Terminal
    let dialogs: HerdrCoreTabDialogCoordinator

    var body: some View {
        if terminal.isLive {
            Button("Kill…", systemImage: "xmark.octagon", role: .destructive) {
                dialogs.requestKill(terminal, controller: controller)
            }
            .disabled(!controller.isActive)
        }
    }
}

private struct HerdrCoreTabDialogsModifier: ViewModifier {
    let dialogs: HerdrCoreTabDialogCoordinator

    func body(content: Content) -> some View {
        content.background {
            killDialog
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    private var killDialog: some View {
        Color.clear.confirmationDialog(
            dialogs.killRequest.map { String(localized: "Kill \($0.title)?") } ?? "",
            isPresented: Binding(
                get: { dialogs.killRequest != nil },
                set: { if !$0 { dialogs.killRequest = nil } }
            ),
            titleVisibility: .visible,
            presenting: dialogs.killRequest
        ) { request in
            Button("Kill Terminal", role: .destructive) {
                request.controller.kill(request.address, core: request.core)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The program is hung up and ends. Detaching keeps it running instead.")
        }
    }
}

extension View {
    /// Attach the herdr-core kill dialog driven by `coordinator`.
    func herdrCoreTabDialogs(coordinator: HerdrCoreTabDialogCoordinator) -> some View {
        modifier(HerdrCoreTabDialogsModifier(dialogs: coordinator))
    }
}
