//
//  TerminalView+HerdrCore.swift
//  rootshell
//
//  herdr-core entry points on the terminal view: starting a controller on a
//  gateway and hosting the terminal list over the gateway's shell.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UIKit

extension Ghostty.TerminalView {

    /// A gateway card (herdr or herdr-core) covers the shell: keys and
    /// gestures must not reach it.
    var coversGatewayShell: Bool {
        waitingForGatewayReveal || herdrController?.showsGatewayStatus == true || herdrCoreController?.showsGatewayCard == true
            || showsRexGatewayCard
    }

    /// Turns this view into a herdr-core gateway. Idempotent.
    func startHerdrCore(sessionName: String?) {
        guard allowsHerdrControlDiscoveryAttach,
              let tabsModel = TmuxWindowRegistry.tabsModel(for: windowId) else { return }
        herdrCoreAutoAttachSuppressed = false
        HerdrCoreController.start(on: self, tabsModel: tabsModel, sessionName: sessionName)
    }

    /// Auto-start hook for connections configured for herdr-core.
    func startHerdrCoreIfConfigured() {
        guard herdrCoreController == nil, !herdrCoreAutoAttachSuppressed,
              let sshConfig = connectionConfig.sshConfigForHistory,
              sshConfig.herdrCoreAutoEnable else { return }
        if let remoteCommand = sshConfig.remoteCommand, !remoteCommand.isEmpty { return }
        startHerdrCore(sessionName: sshConfig.herdrCoreSessionNameForConnection)
    }

    /// The core that stores this pane's uploads with `terminal.put`. A
    /// terminal on an added machine (`box/t7`) is reachable only through its
    /// core, so it never falls back to the gateway's SFTP or a local path:
    /// while the core is unreachable the upload fails instead.
    var herdrCoreUploadTarget: (controller: HerdrCoreController, address: String)? {
        guard let binding = herdrCorePaneBinding,
              let controller = HerdrCoreController.controller(forGateway: binding.gatewayUUID),
              controller.supportsPut || binding.address.contains("/") else { return nil }
        return (controller, binding.address)
    }

    /// Pasted or dropped files go to the core with `terminal.put`, which
    /// stores them beside the terminal and answers with their path. Shows the
    /// same progress banner as an SFTP upload.
    func putHerdrCoreAttachments(
        _ attachments: [PasteAttachment],
        controller: HerdrCoreController,
        address: String,
        format: PasteInsertFormat
    ) {
        herdrCoreUploadTask?.cancel()
        let task = Task { @MainActor [weak self, weak controller] in
            // Only the current upload may move the banner; a cancelled one
            // must not insert paths or hide a newer upload's banner.
            func post(_ state: AttachmentUploadState?) {
                guard !Task.isCancelled, let self else { return }
                NotificationCenter.default.post(
                    name: .ghosttyAttachmentUploadStateChanged, object: self,
                    userInfo: state.map { ["state": $0] }
                )
            }
            post(.connecting)
            var paths: [String] = []
            do {
                for (index, attachment) in attachments.enumerated() {
                    try Task.checkCancellation()
                    guard let controller else { throw HerdrCoreError.closed }
                    post(.uploading(fileName: attachment.suggestedName, fileIndex: index,
                                    totalFiles: attachments.count, progress: 0))
                    paths.append(try await controller.put(attachment.data, name: attachment.suggestedName, into: address))
                }
                try Task.checkCancellation()
                post(.completed(paths: paths))
                self?.handleUploadCompletion(paths: paths, format: format)
                try await Task.sleep(for: .seconds(2))
            } catch is CancellationError {
                return
            } catch {
                post(.failed(error))
                try? await Task.sleep(for: .seconds(4))
            }
            post(nil)
        }
        herdrCoreUploadTask = task
    }

    /// The terminal list is a plain hosted subview; the gateway keeps first
    /// responder and its navigation gestures.
    func updateHerdrCoreGatewayOverlay() {
        guard let controller = herdrCoreController, controller.showsGatewayCard else {
            herdrCoreGatewayHost?.willMove(toParent: nil)
            herdrCoreGatewayHost?.view.removeFromSuperview()
            herdrCoreGatewayHost?.removeFromParent()
            herdrCoreGatewayHost = nil
            if herdrController?.showsGatewayStatus != true, !showsRexGatewayCard { rendererLayer?.isHidden = false }
            return
        }
        guard herdrCoreGatewayHost == nil else { return }
        #if targetEnvironment(macCatalyst)
        clearCursorRegistration()
        #endif
        rendererLayer?.isHidden = true
        UIView.performWithoutAnimation {
            let host = UIHostingController(rootView: HerdrCoreGatewayView(controller: controller))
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
                host.view.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            host.didMove(toParent: parent)
            herdrCoreGatewayHost = host
        }
    }
}
