//
//  TerminalView+RexFiles.swift
//  rootshell
//
//  Files in a Rex pane. Pasted, dropped and picked files go to the
//  terminal's machine through the server, which types their paths; a
//  server on this Mac reads them in place when it can. File links and
//  paths on screen come down to open or preview.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension Ghostty.TerminalView {

    enum RexFileOrigin {
        case paste, drop, picker
    }

    /// The server and block behind a Rex pane.
    var rexFileContext: (controller: RexController, sessionID: String, blockID: String)? {
        guard let binding = rexPaneBinding,
              let controller = RexController.controller(forGateway: binding.gatewayUUID) else { return nil }
        return (controller, binding.sessionID, binding.blockID)
    }

    private var rexFileBlock: RexBlock? {
        guard let context = rexFileContext else { return nil }
        return context.controller.block(sessionID: context.sessionID, blockID: context.blockID)
    }

    // MARK: - Sending files

    /// Files among pasted, dropped or picked items. Text never comes here.
    func rexSendFiles(from providers: [NSItemProvider], origin: RexFileOrigin) {
        Task { @MainActor [weak self] in
            let incoming = await RexIncomingFiles.load(providers)
            self?.rexDeliver(incoming, origin: origin)
        }
    }

    func rexDeliver(_ incoming: RexIncomingFiles, origin: RexFileOrigin) {
        if let surface, ghostty_surface_input_suppressed(surface) {
            Self.removeTemporary(incoming.temporary)
            return
        }
        let folders = incoming.folders
        let regular = incoming.files.filter { !$0.source.isDirectory }
        func folderText() -> String? {
            guard let paths = escapedShellPaths(folders.map(\.path)) else { return nil }
            return regular.isEmpty ? paths : paths + " "
        }
        guard let context = rexFileContext, let transfer = try? context.controller.fileTransfer() else {
            Self.removeTemporary(incoming.temporary)
            if !folders.isEmpty {
                guard let text = folderText() else { return }
                insertPastedText(text)
            }
            guard !regular.isEmpty else { return }
            rexAlert(
                title: String(localized: "Upload Unavailable"),
                message: String(localized: "rootshell is not connected to this pane's server.")
            )
            return
        }
        guard let target = rexFileBlock, target.isAvailable else {
            Self.removeTemporary(incoming.temporary)
            return
        }
        let local = transfer.isLocalSocket && target.host == nil && target.supportsTerminalFiles
        let kinds = transfer.channel.revision >= 49 ? (target.drop ?? []) : []
        guard target.supportsTerminalFiles ||
                ((regular.isEmpty || kinds.contains("file")) && (folders.isEmpty || kinds.contains("directory"))) else {
            Self.removeTemporary(incoming.temporary)
            rexAlert(title: String(localized: "Upload Unavailable"),
                     message: String(localized: "This pane cannot accept the selected items."))
            return
        }
        let sendFolders = !local && kinds.contains("directory") && (regular.isEmpty || kinds.contains("file"))
        // The server types uploaded names itself. Check the whole batch
        // before sending it or inserting a folder prefix locally.
        if target.supportsTerminalFiles && !incoming.files.allSatisfy({ CompletionQuoting.isInsertable($0.source.name) }) {
            Self.removeTemporary(incoming.temporary)
            rejectShellInsertion()
            return
        }
        if !sendFolders && !local && !folders.isEmpty {
            guard let text = folderText(), insertPastedText(text) else {
                Self.removeTemporary(incoming.temporary)
                return
            }
        }
        let files = (sendFolders || local ? incoming.files : regular).map(\.source)
        guard !files.isEmpty else {
            Self.removeTemporary(incoming.temporary)
            return
        }
        if local {
            rexDeliverLocally(incoming, transfer: transfer, sessionID: context.sessionID, blockID: context.blockID)
            return
        }
        let useDrop = kinds.contains("file") || sendFolders
        let sources = files
        let upload = { [weak self] in
            self?.rexUpload(sources, temporary: incoming.temporary,
                            transfer: transfer, sessionID: context.sessionID, blockID: context.blockID, useDrop: useDrop,
                            supportsTerminalFiles: target.supportsTerminalFiles)
        }
        guard origin != .picker, AttachmentUploadPreferences.promptsBeforeUpload else {
            upload()
            return
        }
        // Asked to confirm but nowhere to ask, such as a pane that left its
        // window while the files loaded: nothing is sent.
        guard let presenter = rexPresenter else {
            Self.removeTemporary(incoming.temporary)
            return
        }
        resignFirstResponder()
        let sheet = RexUploadSheet(
            files: sources,
            server: context.controller.serverName,
            onUpload: { [weak self] in
                presenter.dismiss(animated: true)
                self?.becomeFirstResponder()
                upload()
            },
            onCancel: { [weak self] in
                presenter.dismiss(animated: true)
                self?.becomeFirstResponder()
                Self.removeTemporary(incoming.temporary)
            }
        )
        presenter.present(UIHostingController(rootView: sheet), animated: true)
    }

    /// A server on this Mac reads what it can where it is, and those paths
    /// are typed here; only files it cannot read are uploaded.
    private func rexDeliverLocally(_ incoming: RexIncomingFiles, transfer: RexFileTransfer, sessionID: String, blockID: String) {
        Task { @MainActor [weak self] in
            var local: [(path: String, file: RexIncomingFile)] = []
            var made: [URL] = []
            for file in incoming.files {
                switch file.source {
                case .directory(let url, _): local.append((url.path, file))
                case .file(let url, _):
                    local.append((file.originalPath ?? url.path, file))
                case .data(let data, let name):
                    // Pasted image data gets a file the server can open.
                    let folder = FileManager.default.temporaryDirectory
                        .appendingPathComponent("RexUploads/\(UUID().uuidString)", isDirectory: true)
                    let url = folder.appendingPathComponent(RexFileTransfer.safeFileName(name))
                    guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                          (try? data.write(to: url)) != nil else { continue }
                    local.append((url.path, RexIncomingFile(source: .file(url, name: name), originalPath: nil)))
                    made.append(url)
                }
            }
            let paths = local.filter { !$0.file.source.isDirectory }.map(\.path)
            let readable = paths.isEmpty ? Set<String>() : (try? await transfer.grantFileAccess(paths)) ?? []
            guard let self else { return }
            let typed = local.filter { $0.file.source.isDirectory || readable.contains($0.path) }
            // A typed copy must outlive this paste; the rest go once sent.
            let typedPaths = Set(typed.map(\.path))
            let removable = (incoming.temporary + made).filter { !typedPaths.contains($0.path) }
            let rest = local.filter { !typedPaths.contains($0.path) }
            if !typed.isEmpty {
                guard let text = self.escapedShellPaths(typed.map(\.path)) else {
                    Self.removeTemporary(incoming.temporary + made)
                    return
                }
                _ = self.insertPastedText(rest.isEmpty ? text : text + " ", recordHistory: false)
            }
            if rest.isEmpty {
                Self.removeTemporary(removable)
            } else {
                self.rexUpload(rest.map(\.file.source), temporary: removable,
                               transfer: transfer, sessionID: sessionID, blockID: blockID)
            }
        }
    }

    /// Shows the same progress banner as an SFTP upload.
    private func rexUpload(_ sources: [RexUploadSource], temporary: [URL], transfer: RexFileTransfer, sessionID: String, blockID: String, useDrop: Bool = false, supportsTerminalFiles: Bool = true) {
        activeUploader?.cancel()
        activeUploader = nil
        herdrCoreUploadTask?.cancel()
        herdrCoreUploadTask = nil
        rexUploadTask?.cancel()
        rexUploadTask = Task { @MainActor [weak self] in
            defer { Self.removeTemporary(temporary) }
            self?.rexPostUpload(.connecting)
            do {
                let names = try await transfer.upload(sources, sessionID: sessionID, blockID: blockID, useDrop: useDrop,
                                                      supportsTerminalFiles: supportsTerminalFiles) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.rexPostUpload(.uploading(
                            fileName: progress.fileName, fileIndex: progress.fileIndex,
                            totalFiles: progress.fileCount, progress: progress.fraction))
                    }
                }
                try Task.checkCancellation()
                guard !names.isEmpty else { self?.rexPostUpload(nil); return }
                self?.rexPostUpload(.completed(paths: names))
                try await Task.sleep(for: .seconds(2))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.rexPostUpload(.failed(error))
                try? await Task.sleep(for: .seconds(4))
            }
            self?.rexPostUpload(nil)
        }
    }

    /// A cancelled upload must not move the banner of the one after it.
    private func rexPostUpload(_ state: AttachmentUploadState?) {
        guard let task = rexUploadTask, !task.isCancelled else { return }
        NotificationCenter.default.post(
            name: .ghosttyAttachmentUploadStateChanged, object: self,
            userInfo: state.map { ["state": $0] }
        )
    }

    nonisolated static func removeTemporary(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
            // Each copy sits alone in a folder of its own.
            let folder = url.deletingLastPathComponent()
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    // MARK: - Pickers

    func rexInsertFiles() {
        guard let presenter = rexPresenter else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        let coordinator = RexPickerCoordinator(documents: { [weak self] urls in
            self?.rexDeliver(.picked(urls), origin: .picker)
        })
        picker.delegate = coordinator
        coordinator.retain(while: picker)
        presenter.present(picker, animated: true)
    }

    func rexInsertPhotos() {
        guard let presenter = rexPresenter else { return }
        var configuration = PHPickerConfiguration()
        configuration.selectionLimit = rexFileBlock?.supportsTerminalFiles == true ? 0 : RexDrop.maxItems
        configuration.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: configuration)
        let coordinator = RexPickerCoordinator(documents: { _ in }, photos: { [weak self] providers in
            self?.rexSendFiles(from: providers, origin: .picker)
        })
        picker.delegate = coordinator
        coordinator.retain(while: picker)
        presenter.present(picker, animated: true)
    }

    func rexInsertPath() {
        guard rexFileBlock?.supportsTerminalFiles == true,
              let context = rexFileContext, let presenter = rexPresenter else { return }
        resignFirstResponder()
        let view = RexInsertPathView(
            controller: context.controller, sessionID: context.sessionID, blockID: context.blockID,
            onPick: { [weak self] path in
                presenter.dismiss(animated: true) {
                    guard let self else { return }
                    self.becomeFirstResponder()
                    guard let text = self.escapedShellPaths([path]) else { return }
                    _ = self.insertPastedText(text, recordHistory: false)
                }
            },
            onCancel: { [weak self] in
                presenter.dismiss(animated: true)
                self?.becomeFirstResponder()
            }
        )
        presenter.present(UIHostingController(rootView: view), animated: true)
    }

    // MARK: - Files on screen

    /// A path or `file:` link in a Rex pane names a file on the terminal's machine.
    static func rexFilePath(fromLink link: String) -> String? {
        guard let url = URL(string: link), let scheme = url.scheme else {
            return link.isEmpty ? nil : link
        }
        guard scheme.lowercased() == "file", !url.path.isEmpty else { return nil }
        return url.path
    }

    /// Opens a file of the terminal's machine here, as `rex open` would.
    func rexOpenFile(_ path: String) {
        guard rexFileBlock?.supportsTerminalFiles == true, let context = rexFileContext else { return }
        Task { @MainActor [weak self] in
            do {
                try await context.controller.openServerFile(path: path, sessionID: context.sessionID, blockID: context.blockID)
            } catch {
                self?.rexAlert(title: String(localized: "Couldn't Open File"), message: RexFileTransfer.describe(error))
            }
        }
    }

    /// Previews the files whose paths or `file:` links are visible.
    func rexQuickLookScreen() {
        guard let surface, let size = surfaceSize,
              let text = Ghostty.Surface.readTopRows(Int(size.rows), cols: Int(size.columns), surface: surface) else { return }
        rexQuickLook(paths: RexScreenPaths.candidates(in: text), showsEmpty: true)
    }

    func rexQuickLook(paths: [String], showsEmpty: Bool = false) {
        guard rexFileBlock?.supportsTerminalFiles == true, let context = rexFileContext else { return }
        let transfer: RexFileTransfer
        do { transfer = try context.controller.fileTransfer() } catch {
            rexAlert(title: String(localized: "Quick Look Unavailable"), message: RexFileTransfer.describe(error))
            return
        }
        Task { @MainActor [weak self] in
            // Most candidates are not files; those fail quietly.
            var found: [Int: URL] = [:]
            var refused: [String] = []
            await withTaskGroup(of: (Int, Result<URL, Error>).self) { group in
                var next = 0
                func add() {
                    guard next < paths.count else { return }
                    let index = next
                    next += 1
                    group.addTask {
                        do {
                            return (index, .success(try await transfer.downloadTerminalFile(
                                path: paths[index], sessionID: context.sessionID, blockID: context.blockID,
                                cache: true, maxSize: Self.quickLookMaxSize)))
                        } catch { return (index, .failure(error)) }
                    }
                }
                for _ in 0..<4 { add() }
                while let (index, result) = await group.next() {
                    switch result {
                    case .success(let url): found[index] = url
                    case .failure(let error as RexActionFailure) where error.message.contains("too large"):
                        refused.append(error.message)
                    case .failure: break
                    }
                    add()
                }
            }
            guard let self else { return }
            let files = found.keys.sorted().compactMap { found[$0] }
            guard !files.isEmpty else {
                if let message = refused.first {
                    self.rexAlert(title: String(localized: "Nothing to Preview"), message: message)
                } else if showsEmpty {
                    self.rexAlert(
                        title: String(localized: "Nothing to Preview"),
                        message: String(localized: "Quick Look previews files whose paths or file links are visible in this pane.")
                    )
                }
                return
            }
            _ = RexFilePreview.present(files, over: self.window)
        }
    }

    private static let quickLookMaxSize = 200 * 1024 * 1024

    // MARK: - Menus

    /// Insert and Quick Look, for a Rex pane's context menu.
    func rexFileMenuItems() -> [UIMenuElement] {
        guard let source = rexFileBlock, source.isAvailable, let controller = RexController.controller(for: self) else { return [] }
        var insert: [UIMenuElement] = []
        if source.supportsTerminalFiles || ((controller.channel?.revision ?? 0) >= 49 && source.drop?.contains("file") == true) {
            insert.append(UIAction(title: String(localized: "File…"), image: UIImage(systemName: "doc")) { [weak self] _ in
                self?.rexInsertFiles()
            })
            insert.append(UIAction(title: String(localized: "Photo…"), image: UIImage(systemName: "photo")) { [weak self] _ in
                self?.rexInsertPhotos()
            })
        }
        if source.supportsTerminalFiles {
            insert.append(UIAction(title: String(localized: "Path…"), image: UIImage(systemName: "folder")) { [weak self] _ in
                self?.rexInsertPath()
            })
        }
        guard !insert.isEmpty else { return [] }
        var items: [UIMenuElement] = [
            UIMenu(title: String(localized: "Insert"), image: UIImage(systemName: "square.and.arrow.down.on.square"), children: insert)
        ]
        guard source.supportsTerminalFiles else { return items }
        items.append(UIAction(title: String(localized: "Quick Look"), image: UIImage(systemName: "eye")) { [weak self] _ in
            self?.rexQuickLookScreen()
        })
        if let binding = rexPaneBinding, controller.creators?.hasFileBrowser == true, source.host == nil {
            items.append(UIAction(title: String(localized: "Browse Files in Split"), image: UIImage(systemName: "folder")) {
                [weak controller] _ in
                controller?.perform { [weak controller] in try await controller?.openFileBrowser(beside: binding) }
            })
        }
        return items
    }

    /// Open and Quick Look for a file link in a Rex pane, beside Copy.
    func rexLinkMenuItems(for link: String) -> [UIMenuElement]? {
        guard isRexPane, let path = Self.rexFilePath(fromLink: link) else { return nil }
        let copy = UIAction(title: String(localized: "Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = link
            ClipboardHistoryManager.shared.record(link, source: .copyLink)
        }
        guard rexFileBlock?.supportsTerminalFiles == true else { return [copy] }
        return [
            UIAction(title: String(localized: "Open"), image: UIImage(systemName: "arrow.up.forward.app")) { [weak self] _ in
                self?.rexOpenFile(path)
            },
            UIAction(title: String(localized: "Quick Look"), image: UIImage(systemName: "eye")) { [weak self] _ in
                self?.rexQuickLook(paths: [path], showsEmpty: false)
            },
            copy
        ]
    }

    // MARK: - Presenting

    private var rexPresenter: UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let controller = next as? UIViewController { return controller.topmostPresented }
            responder = next
        }
        return window?.rootViewController?.topmostPresented
    }

    func rexAlert(title: String, message: String) {
        guard let presenter = rexPresenter else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        presenter.present(alert, animated: true)
    }
}

/// Hands a picker's choice back, and lives as long as the picker does.
@MainActor
final class RexPickerCoordinator: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private static var living: Set<RexPickerCoordinator> = []
    private let documents: ([URL]) -> Void
    private let photos: ([NSItemProvider]) -> Void

    init(documents: @escaping ([URL]) -> Void, photos: @escaping ([NSItemProvider]) -> Void = { _ in }) {
        self.documents = documents
        self.photos = photos
    }

    func retain(while picker: UIViewController) {
        Self.living.insert(self)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Self.living.remove(self)
        documents(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Self.living.remove(self)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        Self.living.remove(self)
        if !results.isEmpty { photos(results.map(\.itemProvider)) }
    }
}
