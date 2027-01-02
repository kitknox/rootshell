import RootshellEffects
import SwiftUI

/// The app icon that bounces while a window's sessions come back. One stage
/// per window, so a launch never restarts it between its steps.
struct SessionRestoreOverlay: View {
    let tabsModel: TabsModel
    /// The window's own tabs are still being rebuilt.
    let isRestoringWindow: Bool
    let isExposed: Bool
    let colors: ThemeManager.ThemeInfo.ThemeColors?
    @Setting(Settings.SessionRestore.animation) private var isOn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Moment {
        case waiting
        /// The tab has its panes but is not on display yet: carry on, but
        /// never start here.
        case arriving
        case done
    }

    var body: some View {
        if isOn, !reduceMotion, !isExposed {
            Stage(tabsModel: tabsModel, moment: moment, icon: AppIconManager.shared.selectedVariant.restoreIcon, isLight: isLight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var moment: Moment {
        guard let tab = tabsModel.selectedTab else {
            return isRestoringWindow || tabsModel.awaitsServerTabs ? .waiting : .done
        }
        // A password or a retry needs the room.
        if tab.focusedTerminal?.state.showsReconnectionOverlay == true { return .done }
        if tab.awaitingTmuxReconcile, tab.splitTree.isEmpty { return .waiting }
        if tabsModel.displayedTabID == nil, tabsModel.pendingProjection != nil { return .waiting }
        // An adopted window gets its panes a moment later.
        guard !tab.splitTree.isEmpty else { return tab.isMultiplexerWindow ? .waiting : .done }
        return tabsModel.displayedTabID == tab.id ? .done : .arriving
    }

    private var isLight: Bool {
        Color(hex: (colors ?? .default).background)?.luminance ?? 0 > 0.5
    }

    private struct Stage: UIViewRepresentable {
        let tabsModel: TabsModel
        let moment: Moment
        let icon: SessionRestoreIcon
        let isLight: Bool

        func makeUIView(context: Context) -> SessionRestoreView {
            let view = SessionRestoreView(drawProhibited: { Ghostty.isSecureDrawProhibitedAtomic })
            view.onPresentingChange = { [weak tabsModel] isPresenting in
                // It can change inside a view update.
                Task { @MainActor in tabsModel?.showsRestoreAnimation = isPresenting }
            }
            return view
        }

        func updateUIView(_ view: SessionRestoreView, context: Context) {
            view.icon = icon
            view.isLight = isLight
            switch moment {
            case .waiting: view.wait()
            case .arriving: break
            case .done: view.leave()
            }
        }

        static func dismantleUIView(_ view: SessionRestoreView, coordinator: ()) {
            view.stop()
        }
    }
}
