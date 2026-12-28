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
        let target: HerdrCore.TerminalIdentity
        let title: String
    }

    var killRequest: KillRequest?

    func requestKill(_ terminal: HerdrCore.Terminal, target: HerdrCore.TerminalIdentity?, controller: HerdrCoreController) {
        guard let target else {
            controller.lastActionError = String(localized: "Cannot verify the terminal’s identity. Refresh and try again.")
            controller.refreshGateway()
            return
        }
        killRequest = .init(controller: controller, target: target, title: controller.title(of: terminal))
    }
}

/// herdr-core section of a tab context menu. Renders nothing for other tabs.
struct HerdrCoreTabMenuItems: View {
    let tab: TabModel
    let controller: HerdrCoreController

    var body: some View {
        HerdrCoreNewTerminalButton(controller: controller, target: controller.launchTarget(near: tab.herdrCoreAddress))
        if let address = tab.herdrCoreAddress, let terminal = controller.terminal(address), terminal.isLive {
            HerdrCoreKeepButton(controller: controller, terminal: terminal)
        }
    }
}

/// The button captures a specific gateway, terminal or space.
struct HerdrCoreNewTerminalButton: View {
    let controller: HerdrCoreController
    let target: HerdrCoreLaunchTarget

    var body: some View {
        Button("New herdr-core Terminal", systemImage: "plus.rectangle.on.rectangle") {
            controller.newTerminal(target: target)
        }
        .disabled(!controller.isActive)
    }
}

/// Shared by the gateway and unopened terminals in the tab sidebar.
struct HerdrCoreTerminalMenu: View {
    let controller: HerdrCoreController
    let terminal: HerdrCore.Terminal
    let dialogs: HerdrCoreTabDialogCoordinator
    let open: () -> Void

    var body: some View {
        if terminal.isLive {
            Button(controller.openAddresses.contains(terminal.address) ? "Show" : "Open",
                   systemImage: "rectangle.portrait.and.arrow.right", action: open)
            HerdrCoreNewTerminalButton(controller: controller, target: controller.launchTarget(near: terminal.address))
            HerdrCoreKeepButton(controller: controller, terminal: terminal)
            Divider()
            HerdrCoreKillButton(controller: controller, terminal: terminal, dialogs: dialogs)
        } else {
            let target = controller.identity(of: terminal, allowFinished: true)
            Button("Remove", systemImage: "trash", role: .destructive) {
                if let target { controller.perform(.remove, on: target) }
            }
            .disabled(!controller.isActive || target == nil)
        }
    }
}

struct HerdrCoreKeepButton: View {
    let controller: HerdrCoreController
    let terminal: HerdrCore.Terminal

    var body: some View {
        let target = controller.identity(of: terminal)
        Button(terminal.keep == true ? "Don’t Keep" : "Keep After Loss",
               systemImage: terminal.keep == true ? "pin.slash" : "pin") {
            if let target { controller.perform(.keep(terminal.keep != true), on: target) }
        }
        .disabled(!controller.isActive || target == nil)
    }
}

/// Asks to confirm killing a terminal. Renders nothing once it has finished.
struct HerdrCoreKillButton: View {
    let controller: HerdrCoreController
    let terminal: HerdrCore.Terminal
    let dialogs: HerdrCoreTabDialogCoordinator

    var body: some View {
        if terminal.isLive {
            let target = controller.identity(of: terminal)
            Button("Kill…", systemImage: "xmark.octagon", role: .destructive) {
                dialogs.requestKill(terminal, target: target, controller: controller)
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
            dialogs.killRequest.map { String(localized: "Kill \($0.title) (\($0.target.address))?") } ?? "",
            isPresented: Binding(
                get: { dialogs.killRequest != nil },
                set: { if !$0 { dialogs.killRequest = nil } }
            ),
            titleVisibility: .visible,
            presenting: dialogs.killRequest
        ) { request in
            Button("Kill Terminal", role: .destructive) {
                request.controller.perform(.kill, on: request.target)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This ends the program and any dependent child terminals. Detach to keep them running.")
        }
    }
}

extension View {
    /// Attach the herdr-core kill dialog driven by `coordinator`.
    func herdrCoreTabDialogs(coordinator: HerdrCoreTabDialogCoordinator) -> some View {
        modifier(HerdrCoreTabDialogsModifier(dialogs: coordinator))
    }
}
