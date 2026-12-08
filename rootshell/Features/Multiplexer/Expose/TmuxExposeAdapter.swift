//
//  TmuxExposeAdapter.swift
//  rootshell
//
//  Plain tmux (not control mode): one `list-panes -s` row per pane gives the
//  whole session's windows and geometry; `capture-pane -p -e -N` gives a
//  pane's colored rows. tmux has no per-pane output counter the app can rely
//  on, so the row's activity/history/cursor tuple is only a hint and the
//  frame revision is a hash of the capture.
//

import Foundation

nonisolated struct TmuxExposeAdapter: MultiplexerExposeAdapter {
    let type = MultiplexerType.tmux

    /// Printable separator: control characters don't survive every transport.
    static let separator = "<|>"
    /// window_name and pane_title last: free text that may itself contain the separator.
    private static let fields = [
        "window_id", "window_index", "window_active", "window_width", "window_height",
        "window_activity", "window_raw_flags", "pane_id", "pane_active", "pane_left", "pane_top",
        "pane_width", "pane_height", "history_size", "cursor_x", "cursor_y", "cursor_flag",
        // tmux 3.7+ floating panes, and whether rootshell minimized one. Only
        // the active pane's row carries the window's layouts (once per
        // window): on 3.8 they give the floats' stacking, and while zoomed,
        // what is shown.
        "pane_floating_flag", TmuxController.minimizedOption,
        "?pane_active,#{window_layout},", "?pane_active,#{window_visible_layout},",
        "window_name", "pane_title",
    ]
    private static let format = fields.map { "#{\($0)}" }.joined(separator: separator)

    private func target(_ session: String?) -> String {
        session.map { " -t \(MuxScript.dq("=\($0)"))" } ?? ""
    }

    func resolveSessionScript(nonce: String) -> String {
        MuxScript.wrap(
            "echo \(MuxScript.dq(MuxScript.topology(nonce))); tmux list-sessions -F \"#{session_name}\" 2>/dev/null",
            nonce: nonce
        )
    }

    func tickScript(session: String?, request: MuxTickRequest, nonce: String) -> String {
        var body = "command -v tmux >/dev/null 2>&1 || echo \(MuxScript.dq(MuxScript.unsupportedMarker))"
        body += "; echo \(MuxScript.dq(MuxScript.topology(nonce)))"
        body += "; tmux list-panes -s\(target(session)) -F \(MuxScript.dq(Self.format)) 2>/dev/null"
        for paneID in request.fetch {
            let id = MuxScript.dq(paneID)
            body += "; \(MuxScript.paneMarker(nonce: nonce, id: paneID))"
            // -N (keep trailing spaces, 3.1+) so colored bars keep their width; older tmux falls back.
            body += "; tmux capture-pane -p -e -N -t \(id) 2>/dev/null || tmux capture-pane -p -e -t \(id) 2>/dev/null"
        }
        return MuxScript.wrap(body, nonce: nonce)
    }

    private struct Row {
        let windowID: String
        let windowIndex: Int
        let windowActive: Bool
        let windowWidth: Int
        let windowHeight: Int
        let activity: String
        let flags: String
        let paneID: String
        let paneActive: Bool
        let rect: MuxCellRect
        let historySize: String
        let cursor: MuxCursor
        let floating: Bool
        let minimized: Bool
        /// The window's layout and visible layout, on the active pane's row.
        let layout: String
        let visibleLayout: String
        let windowName: String
        let paneTitle: String
    }

    private func row(_ line: Substring) -> Row? {
        let parts = line.components(separatedBy: Self.separator)
        guard parts.count >= Self.fields.count else { return nil }
        func int(_ i: Int) -> Int { Int(parts[i]) ?? 0 }
        return Row(
            windowID: parts[0],
            windowIndex: int(1),
            windowActive: parts[2] == "1",
            windowWidth: int(3),
            windowHeight: int(4),
            activity: parts[5],
            flags: parts[6],
            paneID: parts[7],
            paneActive: parts[8] == "1",
            rect: MuxCellRect(x: int(9), y: int(10), width: int(11), height: int(12)),
            historySize: parts[13],
            cursor: MuxCursor(x: int(14), y: int(15), visible: parts[16] != "0"),
            floating: parts[17] == "1",
            minimized: parts[17] == "1" && !parts[18].isEmpty,
            layout: parts[19],
            visibleLayout: parts[20],
            windowName: parts[21],
            paneTitle: parts[22...].joined(separator: Self.separator)
        )
    }

    func parseTick(output: String, session _: String?, nonce: String) -> MuxTickResult? {
        let sections = MuxScript.sections(of: output, nonce: nonce)
        guard sections.found, !sections.unsupported else { return nil }
        let rows = sections.topology.split(separator: "\n").compactMap(row)
        guard !rows.isEmpty else { return nil }

        var order: [String] = []
        var byWindow: [String: [Row]] = [:]
        for r in rows {
            if byWindow[r.windowID] == nil { order.append(r.windowID) }
            byWindow[r.windowID, default: []].append(r)
        }
        order.sort { (byWindow[$0]?.first?.windowIndex ?? 0) < (byWindow[$1]?.first?.windowIndex ?? 0) }

        var tabs: [MuxTab] = []
        var cursors: [String: MuxCursor] = [:]
        var hints: [String: String] = [:]
        for (index, windowID) in order.enumerated() {
            guard let rows = byWindow[windowID], let first = rows.first else { continue }
            var group = Self.stackedFloatingLast(rows)
            let zoomed = first.flags.contains("Z")
            let shownWhileZoomed = zoomed ? Self.shownWhileZoomed(rows) : nil
            // The zoom target fills the window under the floats kept above
            // it, stacked as shown: its saved place may be in front of them.
            if let shown = shownWhileZoomed {
                let byID = Dictionary(rows.map { ($0.paneID, $0) }, uniquingKeysWith: { a, _ in a })
                group = ([shown.zoomed] + shown.above).compactMap { byID[$0] }
            }
            var panes: [MuxPane] = []
            for r in group {
                cursors[r.paneID] = r.cursor
                hints[r.paneID] = "\(r.activity)|\(r.historySize)|\(r.cursor.x)|\(r.cursor.y)|\(r.rect.width)x\(r.rect.height)"
                // A zoomed window shows its zoomed pane full size, and on tmux
                // 3.8 the floating panes kept above the zoom.
                let isZoomedPane = shownWhileZoomed.map { $0.zoomed == r.paneID } ?? r.paneActive
                if zoomed, !isZoomedPane, shownWhileZoomed?.above.contains(r.paneID) != true { continue }
                if r.minimized, !(zoomed && isZoomedPane) { continue }
                let rect = zoomed && isZoomedPane
                    ? MuxCellRect(x: 0, y: 0, width: first.windowWidth, height: first.windowHeight)
                    : r.rect
                panes.append(MuxPane(id: r.paneID, rect: rect, isActive: r.paneActive,
                                     isPreviewable: true, title: r.paneTitle))
            }
            let badgeFlags = first.flags.filter { "#!~Z".contains($0) }
            tabs.append(MuxTab(
                id: windowID,
                index: index,
                title: first.windowName.isEmpty ? "\(first.windowIndex)" : "\(first.windowIndex): \(first.windowName)",
                isActive: first.windowActive,
                cols: first.windowWidth,
                rows: first.windowHeight,
                panes: panes,
                badge: badgeFlags.isEmpty ? nil : String(badgeFlags)
            ))
        }

        var frames: [String: MuxPaneFrame] = [:]
        for section in sections.panes {
            // SGR state is threaded across the whole capture; close it.
            let ansi = section.body + "\u{1b}[0m"
            frames[section.id] = MuxPaneFrame(
                ansi: ansi,
                cursor: cursors[section.id],
                revision: MuxExposeIdentity.contentRevision(section.body)
            )
        }
        var result = MuxTickResult(
            snapshot: MuxExposeSnapshot(tabs: tabs, activeTabID: tabs.first(where: \.isActive)?.id),
            frames: frames,
            unchanged: [],
            truncated: sections.truncated
        )
        result.changeHints = hints
        return result
    }

    /// Tiled panes first, then floating ones back to front, so each draws
    /// over what it floats above. tmux 3.7 gives no stacking: list order.
    private static func stackedFloatingLast(_ rows: [Row]) -> [Row] {
        let floating = rows.filter(\.floating)
        guard !floating.isEmpty else { return rows }
        let depth = rows.lazy.compactMap { $0.layout.isEmpty ? nil : TmuxWindowLayout.parse($0.layout) }.first
            .map { Dictionary($0.floating.map { ("%\($0.paneId)", $0.z) }, uniquingKeysWith: { a, _ in a }) } ?? [:]
        let stacked = floating.enumerated().sorted { lhs, rhs in
            let a = depth[lhs.element.paneID] ?? -lhs.offset, b = depth[rhs.element.paneID] ?? -rhs.offset
            return a > b
        }.map(\.element)
        return rows.filter { !$0.floating } + stacked
    }

    /// While zoomed, tmux 3.8's visible layout names the zoomed pane (the
    /// active pane may be a float kept above it) and those floats, back to
    /// front. Nil on a server without JSON layouts: the active pane is the
    /// zoomed one.
    private static func shownWhileZoomed(_ rows: [Row]) -> (zoomed: String, above: [String])? {
        guard let visible = rows.lazy.compactMap({ $0.visibleLayout.isEmpty ? nil : TmuxWindowLayout.parse($0.visibleLayout) }).first,
              visible.supportsFloating, case let .pane(id, _, _, _, _)? = visible.tiled else { return nil }
        return ("%\(id)", visible.floating.map { "%\($0.paneId)" })
    }

    func focusScript(session: String?, tabID: String) -> String {
        let spec = session.map { "=\($0):\(tabID)" } ?? tabID
        return MuxScript.wrap("tmux select-window -t \(MuxScript.dq(spec))", nonce: "focus")
    }
}
