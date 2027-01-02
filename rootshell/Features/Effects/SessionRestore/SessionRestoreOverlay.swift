import GhosttyKit
import RootshellEffects
import simd
import SwiftUI
import UIKit

/// The panes that wait with you while a window's sessions come back. One
/// stage per window, so a launch never restarts it between its steps.
struct SessionRestoreOverlay: View {
    let tabsModel: TabsModel
    /// The window's own tabs are still being rebuilt.
    let isRestoringWindow: Bool
    let isExposed: Bool
    let colors: ThemeManager.ThemeInfo.ThemeColors?
    @Setting(Settings.SessionRestore.animation) private var isOn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Moment: Equatable {
        case waiting, answered
        /// The tab has its panes, which have not drawn yet.
        case arriving(UUID)
        case ready(UUID)
        case elsewhere
    }

    var body: some View {
        if isOn, !reduceMotion, !isExposed {
            Stage(tabsModel: tabsModel, moment: moment, palette: palette)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var moment: Moment {
        guard let tab = tabsModel.selectedTab else {
            return isRestoringWindow || tabsModel.awaitsServerTabs ? .waiting : .elsewhere
        }
        // A password or a retry needs the room.
        if tab.focusedTerminal?.state.showsReconnectionOverlay == true { return .elsewhere }
        if tab.awaitingTmuxReconcile, tab.splitTree.isEmpty { return .waiting }
        if tabsModel.displayedTabID == nil, let projection = tabsModel.pendingProjection {
            return hasAnswered(projection) ? .answered : .waiting
        }
        // An adopted window gets its panes a moment later.
        guard !tab.splitTree.isEmpty else { return tab.isMultiplexerWindow ? .answered : .elsewhere }
        return tabsModel.displayedTabID == tab.id ? .ready(tab.id) : .arriving(tab.id)
    }

    private func hasAnswered(_ projection: TabsModel.PendingProjection) -> Bool {
        switch projection {
        case .herdr(let target): HerdrController.controller(forGateway: target.gatewayTerminalUUID)?.isActive == true
        case .core(let target): HerdrCoreController.controller(forGateway: target.gatewayTerminalUUID)?.isActive == true
        case .rex(let owner, _): RexController.controller(forGateway: owner)?.isActive == true
        }
    }

    private var palette: SessionRestorePalette {
        let colors = colors ?? .default
        func rgb(_ hex: String) -> SIMD3<Float>? {
            guard let color = Color(hex: hex) else { return nil }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: nil)
            return simd_clamp(SIMD3(Float(r), Float(g), Float(b)), .zero, .one)
        }
        // Blue, green, magenta, yellow, cyan, red.
        let lights = colors.palette.count >= 8 ? [4, 2, 5, 3, 6, 1].compactMap { rgb(colors.palette[$0]) } : [rgb(colors.cursor)].compactMap { $0 }
        return SessionRestorePalette(background: rgb(colors.background) ?? .zero, lights: lights)
    }

    private struct Stage: UIViewRepresentable {
        let tabsModel: TabsModel
        let moment: Moment
        let palette: SessionRestorePalette

        func makeUIView(context: Context) -> SessionRestoreView {
            let view = SessionRestoreView(drawProhibited: { Ghostty.isSecureDrawProhibitedAtomic })
            view.onPresentingChange = { [weak tabsModel] isPresenting in
                // It can change inside a view update.
                Task { @MainActor in tabsModel?.showsRestoreAnimation = isPresenting }
            }
            return view
        }

        func updateUIView(_ view: SessionRestoreView, context: Context) {
            view.palette = palette
            switch moment {
            case .waiting:
                view.wait()
            case .answered:
                view.wait()
                view.wake()
            case .arriving(let id):
                guard view.isActive else { return }
                view.gather(panes(of: id, in: view))
            case .ready(let id):
                guard view.isActive else { return }
                // A tab chosen in the meantime, or a gateway that had to be
                // shown, is not what this was waiting for.
                guard tabsModel.pendingProjection == nil else { return view.leave() }
                view.land { [weak view] in view.map { panes(of: id, in: $0) } ?? [] }
            case .elsewhere:
                if view.isActive { view.leave() }
            }
        }

        static func dismantleUIView(_ view: SessionRestoreView, coordinator: ()) {
            view.stop()
        }

        private func panes(of id: UUID, in view: UIView) -> [SessionRestorePane] {
            guard let tab = tabsModel.tab(withID: id) else { return [] }
            return tab.splitTree.shownLeaves.compactMap { pane in
                guard let host = pane.enclosingSplitHost, host.window != nil, host.window === view.window,
                      let frame = host.visibleFrame(of: pane) else { return nil }
                let terminal = pane.asTerminal
                let picture = terminal.flatMap { $0.hasRenderedFirstFrame && !$0.coversGatewayShell ? $0.rendererLayer : nil }
                return SessionRestorePane(
                    frame: host.convert(frame, to: view),
                    cursor: terminal.flatMap(host.cursorCell(of:)).map { host.convert($0, to: view) }, picture: picture,
                    hasDrawn: terminal?.hasRenderedFirstFrame ?? true)
            }
        }
    }
}
