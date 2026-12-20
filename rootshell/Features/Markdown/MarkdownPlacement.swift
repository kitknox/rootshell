import SwiftUI

extension MainView {
    func openMarkdown(_ document: MarkdownDocument, placement: BrowserPlacement) {
        closeFileManager()
        let index = selectedTabIndex
        let tab = terminals.indices.contains(index) ? terminals[index] : nil
        if let existing = tab?.splitTree.compactMap({ $0 as? MarkdownPaneView }).first(where: {
            $0.document.key == document.key
        }) {
            if let block = document.block, existing.document.session == document.session,
                existing.document.controller === document.controller
            {
                existing.rebind(to: block)
            }
            setFocusedPane(existing, inTab: index)
            return
        }
        func makePane() -> MarkdownPaneView { MarkdownPaneView(document, model: tabsModel) }
        switch connectionPaneOptions.resolve(placement) {
        case .split(let direction):
            guard let target = tab?.focusedPane ?? tab?.splitTree.first else { return }
            insertConnectionPane(
                makePane(), at: target, inTab: index, placement: .split(direction), logLabel: "Markdown")
        case .floating:
            guard let tab else { return }
            let pane = makePane()
            pane.containingTabID = tab.id
            LocalFloatingPanes.shared.addLayer(holding: pane, to: tab)
            setFocusedPane(pane, inTab: index)
        default:
            let pane = makePane()
            insertPaneAsTab(pane, title: pane.presentation.title)
        }
    }

    func previewPath(_ path: String, from terminal: Ghostty.TerminalView) {
        guard !terminal.isHerdrCoreMachinePane else { return }
        let placement: BrowserPlacement = isPhone ? .floating : .split(.right)
        if let context = terminal.rexFileContext {
            Task {
                do {
                    let absolute = try await context.controller.fileTransfer().absolutePreviewPath(
                        path, sessionID: context.sessionID, blockID: context.blockID)
                    guard terminal.rexPaneBinding?.blockID == context.blockID else { return }
                    let document = MarkdownDocument(
                        path: absolute, controller: context.controller, session: context.sessionID,
                        block: context.blockID)
                    openMarkdown(document, placement: placement)
                } catch { context.controller.lastActionError = RexController.message(for: error) }
            }
            return
        }
        guard !terminal.isRexPane else { return }
        let endpoint = FileEndpoint.pane(.init(terminal: terminal, openInFolderTarget: nil))
        // Do not start authentication until the pane has installed its prompt presenter.
        let absolute: String
        if path.hasPrefix("/") {
            absolute = path
        } else if let pwd = terminal.pwd, pwd.hasPrefix("/"), !path.hasPrefix("~"),
            !path.hasPrefix("$HOME/")
        {
            absolute = FileTransferLogic.normalize((pwd as NSString).appendingPathComponent(path))
        } else {
            revealInFileManager(path, from: terminal)
            return
        }
        openMarkdown(MarkdownDocument(path: absolute, endpoint: endpoint), placement: placement)
    }
}

extension Ghostty.TerminalView {
    func markdownActions(_ path: String) -> [UIMenuElement] {
        guard MarkdownDocument.accepts(path) else { return [] }
        return [
            UIAction(
                title: String(localized: "Open Markdown Preview"),
                image: UIImage(systemName: "doc.richtext")
            ) { [weak self] _ in
                guard let self else { return }
                NotificationCenter.default.post(
                    name: .revealInFileManager, object: self,
                    userInfo: [Notification.Name.revealInFileManagerPathKey: path, "markdown": true])
            }
        ]
    }
}
