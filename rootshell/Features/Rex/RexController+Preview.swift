import UIKit

extension RexController {
    func previewAction(
        _ action: RexPreviewAction, request: RexPerformRequest,
        tab: TabModel, terminal: Ghostty.TerminalView?
    ) throws -> Data {
        guard Self.acceptsRemoteControl, isActive, let session = tab.rexSessionId,
            request.sessionID == nil || request.sessionID == session
        else { throw RexActionFailure.refused("Select a connected session") }
        #if !targetEnvironment(macCatalyst)
            guard !Ghostty.isAppBackgroundedAtomic else {
                throw RexActionFailure.refused("rootshell is in the background")
            }
        #endif
        let previews = tab.splitTree.compactMap { $0 as? MarkdownPaneView }.filter {
            $0.document.session == session && $0.document.controller === self
        }
        let args = try JSONDecoder().decode([String: String].self, from: request.args ?? Data("{}".utf8))
        func result(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        if action == .list {
            return try result([
                "panes": previews.map {
                    ["id": $0.uuid.uuidString, "focused": tab.focusedPane === $0, "shared": $0.shared] as [String: Any]
                }
            ])
        }
        if action == .open {
            guard let path = args["path"], path.hasPrefix("/"), MarkdownDocument.accepts(path),
                let block = terminal?.rexPaneBinding?.blockID,
                let placement = RexLocalPaneAction.Placement(
                    rawValue: args["placement"]
                        ?? (UIDevice.current.userInterfaceIdiom == .phone ? "floating" : "right"))
            else { throw RexActionFailure.refused("Specify an absolute Markdown path, terminal and valid placement") }
            let document = MarkdownDocument(path: path, controller: self, session: session, block: block)
            if let existing = previews.first(where: { $0.document.key == document.key }) {
                existing.rebind(to: block)
                focusLocalPane(existing, in: tab)
                return try result(["id": existing.uuid.uuidString])
            }
            let pane = MarkdownPaneView(document, model: tabsModel)
            try insertLocalPane(pane, placement: placement, in: tab)
            return try result(["id": pane.uuid.uuidString])
        }
        guard
            let pane = previews.first(where: {
                if let id = args["id"] { return $0.uuid == UUID(uuidString: id) }
                return previews.count == 1 || tab.focusedPane === $0
            })
        else { throw RexActionFailure.refused("Specify a matching preview id") }
        switch action {
        case .open, .list: break
        case .reload: pane.refresh()
        case .focus: focusLocalPane(pane, in: tab)
        case .scroll, .highlight: pane.jump(args)
        case .close:
            guard tab.splitTree.paneCount > 1,
                !PaneCloseConfirmationPolicy.shouldConfirm(
                    isEnabled: SettingsStore.shared.value(Settings.Window.confirmBeforeClosingPane),
                    paneCount: tab.splitTree.paneCount)
            else { throw RexActionFailure.refused("Close this pane in rootshell") }
            NotificationCenter.default.post(name: .closeSplit, object: pane)
            guard !tab.splitTree.contains(pane) else { throw RexActionFailure.failed("Close failed") }
        default:
            guard pane.shared, request.sessionID == session else {
                throw RexActionFailure.refused("Review is private or session is missing")
            }
            if action != .annotations {
                if action == .comment || action == .reply {
                    guard let text = args["text"], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw RexActionFailure.refused("Supply non-empty review text")
                    }
                }
                let line = Int(args["line"] ?? "") ?? 0
                try pane.review.change(
                    action.rawValue, id: args["comment"] ?? "", line: line, end: line,
                    quote: "", text: args["text"] ?? "", author: "Agent")
            }
            let notes = pane.review.notes.filter { args["status"] != "open" || !$0.resolved }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return try result([
                "id": pane.uuid.uuidString, "path": pane.document.path, "revision": pane.review.revision,
                "annotations": try JSONSerialization.jsonObject(with: encoder.encode(notes)),
            ])
        }
        return try result(["id": pane.uuid.uuidString])
    }
}
